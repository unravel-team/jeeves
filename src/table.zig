// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Allocator = std.mem.Allocator;

fn runeColumns(c: u21) usize {
    if (c == 0x200d) return 0;
    for (@import("unicode_ranges.zig").combining) |range| {
        if (c >= range[0] and c <= range[1] and (c - range[0]) % range[2] == 0) return 0;
    }
    if (c >= 0x1100 and (c <= 0x115f or c == 0x2329 or c == 0x232a or
        (c >= 0x2e80 and c <= 0xa4cf and c != 0x303f) or (c >= 0xac00 and c <= 0xd7a3) or
        (c >= 0xf900 and c <= 0xfaff) or (c >= 0xfe10 and c <= 0xfe19) or (c >= 0xfe30 and c <= 0xfe6f) or
        (c >= 0xff00 and c <= 0xff60) or (c >= 0xffe0 and c <= 0xffe6) or (c >= 0x1f300 and c <= 0x1faff) or
        (c >= 0x20000 and c <= 0x3fffd))) return 2;
    return 1;
}
fn next(s: []const u8, at: *usize) u21 {
    const n = std.unicode.utf8ByteSequenceLength(s[at.*]) catch {
        at.* += 1;
        return 0xfffd;
    };
    if (at.* + n > s.len) {
        at.* += 1;
        return 0xfffd;
    }
    const cp = std.unicode.utf8Decode(s[at.*..][0..n]) catch {
        at.* += 1;
        return 0xfffd;
    };
    at.* += n;
    return cp;
}
const space = @import("text.zig").space;
pub fn columns(s: []const u8) usize {
    var n: usize = 0;
    var at: usize = 0;
    while (at < s.len) n += runeColumns(next(s, &at));
    return n;
}
pub fn cell(a: Allocator, s: []const u8) ![]const u8 {
    var out: std.array_list.Managed(u8) = .init(a);
    var at: usize = 0;
    var pending = false;
    while (at < s.len) {
        const c = next(s, &at);
        if (c < 0x20 or (c >= 0x7f and c <= 0x9f) or space(c)) {
            pending = out.items.len > 0;
            continue;
        }
        if (pending) try out.append(' ');
        pending = false;
        var buffer: [4]u8 = undefined;
        const n = try std.unicode.utf8Encode(c, &buffer);
        try out.appendSlice(buffer[0..n]);
    }
    return out.items;
}
fn wrap(a: Allocator, text: []const u8, width: usize) ![][]const u8 {
    var lines: std.array_list.Managed([]const u8) = .init(a);
    var input = std.mem.splitScalar(u8, text, '\n');
    while (input.next()) |s| {
        var words = std.mem.tokenizeScalar(u8, try cell(a, s), ' ');
        var line: std.array_list.Managed(u8) = .init(a);
        var count: usize = 0;
        const initial = lines.items.len;
        while (words.next()) |word| {
            if (line.items.len != 0 and count + 1 + columns(word) <= width) {
                try line.append(' ');
                try line.appendSlice(word);
                count += 1 + columns(word);
                continue;
            }
            if (line.items.len != 0) {
                try lines.append(line.items);
                line = .init(a);
                count = 0;
            }
            var at: usize = 0;
            while (at < word.len) {
                const start = at;
                const cp = next(word, &at);
                const w = runeColumns(cp);
                if (count + w > width and line.items.len != 0) {
                    try lines.append(line.items);
                    line = .init(a);
                    count = 0;
                }
                try line.appendSlice(word[start..at]);
                count += w;
            }
        }
        if (line.items.len != 0 or lines.items.len == initial) try lines.append(line.items);
    }
    return lines.items;
}
const color = @import("color.zig");
const Palette = color.Palette;
const Style = color.Style;

fn row(a: Allocator, out: *std.Io.Writer, values: []const []const u8, widths: []const usize, palette: Palette, styles: []const Style) !void {
    const cells = try a.alloc([][]const u8, values.len);
    var height: usize = 0;
    for (values, widths, cells) |v, w, *c| {
        c.* = try wrap(a, v, w);
        height = @max(height, c.len);
    }
    for (0..height) |n| {
        var padding: usize = 0;
        for (cells, widths, 0..) |c, w, col| {
            const s = if (n < c.len) c[n] else "";
            if (s.len != 0) {
                try out.splatByteAll(' ', padding);
                // Classify the full value, then decorate each wrapped fragment separately.
                const style = if (styles.len == 0) .bold else styles[col];
                try palette.write(out, if (style == .status) color.statusStyle(values[col]) else style, s);
                padding = 0;
            }
            padding += w -| columns(s);
            padding += 2;
        }
        try out.writeByte('\n');
    }
}
pub fn render(a: Allocator, headers: []const []const u8, rows: []const []const []const u8, width: usize, flexible: usize, fixed: []const usize, palette: Palette, styles: []const Style, out: *std.Io.Writer) anyerror!void {
    const cols = headers.len;
    const widths = try a.alloc(usize, cols);
    const desired = try a.alloc(usize, cols);
    const pinned = try a.alloc(bool, cols);
    @memset(pinned, false);
    for (headers, 0..) |h, c| {
        widths[c] = if (fixed.len > 0) @max(2, columns(h)) else 2;
        if (fixed.len > 0 and c == flexible) widths[c] = @max(widths[c], 24);
        desired[c] = columns(h);
        for (rows) |values| {
            var lines = std.mem.splitScalar(u8, values[c], '\n');
            while (lines.next()) |line| desired[c] = @max(desired[c], columns(try cell(a, line)));
        }
    }
    for (fixed) |c| {
        widths[c] = desired[c];
        pinned[c] = true;
    }
    var minimum = 2 * (cols - 1);
    for (widths) |w| minimum += w;
    if (cols > 2 and (width < 32 or width < minimum)) {
        for (rows, 0..) |values, index| {
            if (index > 0) try out.writeByte('\n');
            for (headers, values, styles) |name, value, style| {
                try palette.write(out, .bold, name);
                try out.writeAll(":\n");
                try row(a, out, &.{value}, &.{width}, palette, &.{style});
            }
        }
        return;
    }
    var remaining = width -| minimum;
    while (remaining > 0) {
        var grew = false;
        for (widths, 0..) |*w, c| {
            if (pinned[c]) continue;
            var n: usize = 0;
            while (n < @as(usize, if (c == flexible) 3 else 1) and remaining > 0 and w.* < desired[c]) : (n += 1) {
                w.* += 1;
                remaining -= 1;
                grew = true;
            }
        }
        if (!grew) break;
    }
    try row(a, out, headers, widths, palette, &.{});
    for (rows) |values| try row(a, out, values, widths, palette, styles);
}

test "wrapped wide and combining characters keep the next column aligned" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var output: std.Io.Writer.Allocating = .init(a);
    try render(a, &.{ "ID", "X" }, &.{&.{ "界界é", "ok" }}, 8, 0, &.{}, .{ .enabled = true }, &.{ .cyan, .status }, &output.writer);
    try std.testing.expectEqualStrings("\x1b[1mID\x1b[0m    \x1b[1mX\x1b[0m\n\x1b[36m界界\x1b[0m  \x1b[32mok\x1b[0m\n\x1b[36mé\x1b[0m\n", output.written());
}
