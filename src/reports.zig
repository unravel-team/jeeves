// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const Runtime = @import("runtime.zig").Runtime;
const state = @import("state.zig");
const List = std.array_list.Managed([]const u8);
const trim = std.mem.trim;
const eql = std.mem.eql;

fn space(c: u21) bool {
    return (c >= 9 and c <= 13) or c == 32 or c == 0x85 or c == 0xa0 or c == 0x1680 or (c >= 0x2000 and c <= 0x200a) or c == 0x2028 or c == 0x2029 or c == 0x202f or c == 0x205f or c == 0x3000;
}
fn trimSpace(text: []const u8) []const u8 {
    var first: usize = 0;
    var last = text.len;
    while (first < last) {
        const len = std.unicode.utf8ByteSequenceLength(text[first]) catch break;
        if (first + len > last or !space(std.unicode.utf8Decode(text[first..][0..len]) catch break)) break;
        first += len;
    }
    while (last > first) {
        var start_ = last - 1;
        while (start_ > first and text[start_] & 0xc0 == 0x80) start_ -= 1;
        if (!space(std.unicode.utf8Decode(text[start_..last]) catch break)) break;
        last = start_;
    }
    return text[first..last];
}

pub fn validFolder(r: *Runtime, folder: []const u8) !void {
    if (folder.len > 0 and (std.ascii.isLower(folder[0]) or std.ascii.isDigit(folder[0]))) {
        for (folder) |c| if (!std.ascii.isLower(c) and !std.ascii.isDigit(c) and c != '.' and c != '-') return r.usage("project folder must use lowercase letters, digits, '.' or '-': {s}", .{try std.json.Stringify.valueAlloc(r.a, folder, .{})});
        return;
    }
    return r.usage("project folder must use lowercase letters, digits, '.' or '-': {s}", .{try std.json.Stringify.valueAlloc(r.a, folder, .{})});
}
pub fn reportPath(i: Instance, parts: []const []const u8) ![]const u8 {
    var path = i.root;
    for (try std.mem.concat(i.r.a, []const u8, &.{ &.{"projects"}, parts })) |part| {
        path = try i.r.path(&.{ path, part });
        const stat = std.Io.Dir.cwd().statFile(i.r.io, path, .{ .follow_symlinks = false }) catch |err| switch (err) {
            error.FileNotFound => continue,
            else => return i.r.failPath("lstat", path, err),
        };
        if (stat.kind == .sym_link) return i.r.fail("report path must not be a symlink: {s}", .{path});
    }
    return path;
}
fn contains(items: []const []const u8, value: []const u8) bool {
    for (items) |item| if (eql(u8, item, value)) return true;
    return false;
}
pub fn folders(i: Instance, project: []const u8) ![][]const u8 {
    const r = i.r;
    const root = try reportPath(i, &.{});
    const index = (try r.read(try reportPath(i, &.{"INDEX.md"}))) orelse "";
    var result = List.init(r.a);
    var rest = index;
    while (std.mem.indexOf(u8, rest, "](")) |at| {
        rest = rest[at + 2 ..];
        const end = std.mem.indexOf(u8, rest, "/progress.md)") orelse continue;
        const name = rest[0..end];
        if (std.mem.indexOfAny(u8, name, "/)") != null or name.len == 0) continue;
        try validFolder(r, name);
        if (!contains(result.items, name)) try result.append(name);
    }
    var dir = std.Io.Dir.cwd().openDir(r.io, root, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => null,
        else => return r.failPath("open", root, err),
    };
    if (dir) |*d| {
        defer d.close(r.io);
        var names = List.init(r.a);
        var it = d.iterate();
        while (try it.next(r.io)) |entry| if (entry.kind == .directory and !contains(result.items, entry.name)) {
            try names.append(try r.a.dupe(u8, entry.name));
        };
        sort(names.items);
        try result.appendSlice(names.items);
    }
    if (project.len > 0) {
        try validFolder(r, project);
        if (!contains(result.items, project)) return r.fail("no project folder named {s}", .{try std.json.Stringify.valueAlloc(r.a, project, .{})});
        return r.a.dupe([]const u8, &.{project});
    }
    return result.items;
}
pub fn sort(items: [][]const u8) void {
    std.mem.sort([]const u8, items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.less);
}
fn findHeading(content: []const u8, heading: []const u8) ?struct { start: usize, end: usize } {
    var pos: usize = 0;
    while (pos <= content.len) {
        const line_end = std.mem.indexOfScalarPos(u8, content, pos, '\n') orelse content.len;
        const line = std.mem.trimEnd(u8, content[pos..line_end], " \t\r");
        if (eql(u8, line, heading)) {
            return .{ .start = pos, .end = if (line_end < content.len) line_end + 1 else content.len };
        }
        if (line_end == content.len) break;
        pos = line_end + 1;
    }
    return null;
}

fn countHeading(content: []const u8, heading: []const u8) usize {
    var count: usize = 0;
    var pos: usize = 0;
    while (pos <= content.len) {
        const line_end = std.mem.indexOfScalarPos(u8, content, pos, '\n') orelse content.len;
        const line = std.mem.trimEnd(u8, content[pos..line_end], " \t\r");
        if (eql(u8, line, heading)) count += 1;
        if (line_end == content.len) break;
        pos = line_end + 1;
    }
    return count;
}

fn isTableSeparator(line: []const u8) bool {
    const trimmed = trim(u8, line, " \t\r");
    if (trimmed.len < 5 or trimmed[0] != '|' or trimmed[trimmed.len - 1] != '|') return false;
    var cols: usize = 0;
    var parts = std.mem.splitScalar(u8, trimmed[1 .. trimmed.len - 1], '|');
    while (parts.next()) |cell| {
        const c = trim(u8, cell, " \t");
        if (c.len < 3) return false;
        var dashes: usize = 0;
        for (c, 0..) |ch, idx| {
            if (ch == '-') dashes += 1 else if (ch == ':' and (idx == 0 or idx + 1 == c.len)) {} else return false;
        }
        if (dashes < 1) return false;
        cols += 1;
    }
    return cols == 3;
}

pub fn entries(r: *Runtime, content: []const u8) ![][]const u8 {
    const unread_h = findHeading(content, "## Unread") orelse return &.{};
    var tail = content[unread_h.end..];
    if (std.mem.startsWith(u8, tail, "## ")) tail = tail[0..0] else if (std.mem.indexOf(u8, tail, "\n## ")) |end| tail = tail[0 .. end + 1];
    var positions: std.array_list.Managed(usize) = .init(r.a);
    for (tail, 0..) |_, n| if ((n == 0 or tail[n - 1] == '\n') and (std.mem.startsWith(u8, tail[n..], "- **") or std.mem.startsWith(u8, tail[n..], "* **"))) {
        try positions.append(n);
    };
    var result = List.init(r.a);
    for (positions.items, 0..) |at, n| try result.append(trimSpace(tail[at..if (n + 1 < positions.items.len) positions.items[n + 1] else tail.len]));
    return result.items;
}
pub fn readReport(i: Instance, folder: []const u8, kind: []const u8) ![]const u8 {
    return (try i.r.read(try reportPath(i, &.{ folder, try std.mem.concat(i.r.a, u8, &.{ kind, ".md" }) }))) orelse "";
}
fn needsYou(r: *Runtime, entry: []const u8) !bool {
    return std.mem.indexOf(u8, try std.ascii.allocLowerString(r.a, entry), "needs you") != null;
}
pub fn unread(i: Instance, project: []const u8, decisions: bool, needs: bool) ![]const u8 {
    var result = List.init(i.r.a);
    for (try folders(i, project)) |folder| {
        for ((&[_][]const u8{ "progress", "decisions" })[0..if (decisions) 2 else 1]) |kind| {
            var selected = List.init(i.r.a);
            for (try entries(i.r, try readReport(i, folder, kind))) |entry| if (!needs or try needsYou(i.r, entry)) {
                try selected.append(entry);
            };
            if (selected.items.len > 0) try result.append(try std.fmt.allocPrint(i.r.a, "## {s} / {s}.md\n\n{s}", .{ folder, kind, try std.mem.join(i.r.a, "\n\n", selected.items) }));
        }
    }
    if (result.items.len == 0) return "Nothing unread.\n";
    return std.mem.concat(i.r.a, u8, &.{ try std.mem.join(i.r.a, "\n\n", result.items), "\n" });
}
pub fn projects(i: Instance) ![]const u8 {
    const r = i.r;
    var rows: std.array_list.Managed([5][]const u8) = .init(r.a);
    try rows.append(.{ "PROJECT", "UNREAD", "DECISIONS", "NEEDS YOU", "TITLE" });
    for (try folders(i, "")) |folder| {
        const progress = try readReport(i, folder, "progress");
        const unread_ = try entries(r, progress);
        var asks: usize = 0;
        for (unread_) |entry| if (try needsYou(r, entry)) {
            asks += 1;
        };
        var title = progress[0 .. std.mem.indexOfScalar(u8, progress, '\n') orelse progress.len];
        if (std.mem.startsWith(u8, title, "#")) title = title[1..];
        title = trimSpace(title);
        if (std.mem.endsWith(u8, title, ": progress")) title = title[0 .. title.len - ": progress".len];
        try rows.append(.{ folder, try std.fmt.allocPrint(r.a, "{d}", .{unread_.len}), try std.fmt.allocPrint(r.a, "{d}", .{(try entries(r, try readReport(i, folder, "decisions"))).len}), try std.fmt.allocPrint(r.a, "{d}", .{asks}), if (title.len == 0) folder else title });
    }
    var widths = [_]usize{ 0, 0, 0, 0 };
    for (rows.items) |row| for (&widths, 0..) |*w, n| {
        w.* = @max(w.*, row[n].len);
    };
    var out: std.Io.Writer.Allocating = .init(r.a);
    for (rows.items) |row| {
        for (widths, 0..) |width, n| {
            try out.writer.writeAll(row[n]);
            try out.writer.splatByteAll(' ', width - row[n].len + 2);
        }
        try out.writer.print("{s}\n", .{row[4]});
    }
    return out.written();
}
pub const NoteOptions = struct { decision: bool = false, whats_new: []const u8 = "", title: []const u8 = "" };
// The report contract uses the local calendar date, not a UTC day boundary.
const TM = extern struct { sec: c_int, min: c_int, hour: c_int, mday: c_int, mon: c_int, year: c_int, wday: c_int, yday: c_int, isdst: c_int, gmtoff: c_long, zone: ?[*:0]const u8 };
extern "c" fn localtime_r(*const i64, *TM) ?*TM;
fn date(r: *Runtime) ![]const u8 {
    const seconds: i64 = @intFromFloat(r.now());
    var tm: TM = undefined;
    if (localtime_r(&seconds, &tm) == null) return error.InvalidTime;
    return std.fmt.allocPrint(r.a, "{d:0>4}-{d:0>2}-{d:0>2}", .{ @as(u32, @intCast(tm.year + 1900)), @as(u32, @intCast(tm.mon + 1)), @as(u32, @intCast(tm.mday)) });
}
fn stripDate(text: []const u8) []const u8 {
    if (!std.mem.startsWith(u8, text, "-") or text.len < 2 or std.mem.indexOfScalar(u8, " \t\r\n\x0c", text[1]) == null) return text;
    const rest = std.mem.trimStart(u8, text[1..], " \t\r\n\x0c");
    if (rest.len < 14 or !std.mem.startsWith(u8, rest, "**") or !eql(u8, rest[12..14], "**")) return text;
    for (rest[2..12], 0..) |c, n| {
        if (n == 4 or n == 7) {
            if (c != '-') return text;
        } else if (!std.ascii.isDigit(c)) return text;
    }
    return rest[14..];
}
pub fn note(i: Instance, folder: []const u8, text: []const u8, opts: NoteOptions) ![]const u8 {
    const r = i.r;
    try validFolder(r, folder);
    const body = trimSpace(stripDate(trimSpace(text)));
    if (body.len == 0) return r.usage("entry text is empty", .{});
    for ([_][]const u8{ opts.title, opts.whats_new }) |s| if (std.mem.indexOfAny(u8, s, "\n\r|") != null) return r.usage("title and whats-new must be single-line table text without '|'", .{});
    const held = try state.lock(r, try r.path(&.{ i.base_state, "reports.lock" }), true);
    defer held.close(r.io);
    const index_path = try reportPath(i, &.{"INDEX.md"});
    const index = (try r.read(index_path)) orelse return r.fail("read report index: file does not exist", .{});
    var lines = List.init(r.a);
    var split = std.mem.splitScalar(u8, if (std.mem.endsWith(u8, index, "\n")) index[0 .. index.len - 1] else index, '\n');
    var table: ?usize = null;
    while (split.next()) |line| {
        if (isTableSeparator(line) and table == null) table = lines.items.len;
        try lines.append(line);
    }
    if (table == null) return r.fail("report index has no 3-column Markdown table separator", .{});
    const dir = try reportPath(i, &.{folder});
    const stat = std.Io.Dir.cwd().statFile(r.io, dir, .{}) catch |err| switch (err) {
        error.FileNotFound => null,
        else => return r.failPath("stat", dir, err),
    };
    const create = stat == null;
    if (create and trimSpace(opts.title).len == 0) return r.fail("no project folder {s}; pass --title to create it", .{try std.json.Stringify.valueAlloc(r.a, folder, .{})});
    var reports: [2][]const u8 = undefined;
    const kinds = [_][]const u8{ "progress", "decisions" };
    for (kinds, 0..) |kind, n| {
        const content = if (create) try std.fmt.allocPrint(r.a, "# {s}: {s}\n\n## Unread\n\n## Log\n", .{ opts.title, kind }) else try readReport(i, folder, kind);
        const unread_h = findHeading(content, "## Unread");
        const log_h = findHeading(content, "## Log");
        if (countHeading(content, "## Unread") != 1 or countHeading(content, "## Log") != 1 or unread_h == null or log_h == null or unread_h.?.start > log_h.?.start) return r.fail("{s}/{s}.md requires '## Unread' and '## Log' headings", .{ folder, kind });
        reports[n] = content;
    }
    const selected: usize = if (opts.decision) 1 else 0;
    var entry: std.Io.Writer.Allocating = .init(r.a);
    var body_lines = std.mem.splitScalar(u8, body, '\n');
    try entry.writer.print("- **{s}** {s}", .{ try date(r), body_lines.next().? });
    while (body_lines.next()) |line| try entry.writer.print("\n  {s}", .{trimSpace(line)});
    const at = findHeading(reports[selected], "## Unread").?.end;
    reports[selected] = try std.fmt.allocPrint(r.a, "{s}\n{s}\n\n{s}", .{ reports[selected][0..at], entry.written(), std.mem.trimStart(u8, reports[selected][at..], "\n") });
    var cells: [3][]const u8 = .{ if (opts.title.len == 0) folder else opts.title, "", "" };
    const needle = try std.fmt.allocPrint(r.a, "]({s}/progress.md)", .{folder});
    for (lines.items, 0..) |line, n| if (std.mem.indexOf(u8, line, needle) != null) {
        var old = std.mem.splitScalar(u8, trim(u8, line, "|"), '|');
        for (&cells) |*cell| cell.* = trimSpace(old.next() orelse return r.fail("malformed index row for {s}", .{folder}));
        if (old.next() != null) return r.fail("malformed index row for {s}", .{folder});
        _ = lines.orderedRemove(n);
        if (n < table.?) table.? -= 1;
        break;
    };
    var links = List.init(r.a);
    for (kinds, reports) |kind, content| {
        var link = try std.fmt.allocPrint(r.a, "[{s}]({s}/{s}.md)", .{ kind, folder, kind });
        const count = (try entries(r, content)).len;
        if (count > 0) link = try std.fmt.allocPrint(r.a, "{s} ({d})", .{ link, count });
        try links.append(link);
    }
    var extra = std.mem.splitSequence(u8, cells[1], ", ");
    while (extra.next()) |link| if (link.len > 0 and !std.mem.startsWith(u8, link, "[progress]") and !std.mem.startsWith(u8, link, "[decisions]")) {
        try links.append(link);
    };
    cells[1] = try std.mem.join(r.a, ", ", links.items);
    if (opts.whats_new.len > 0) cells[2] = if (cells[2].len > 0) try std.fmt.allocPrint(r.a, "{s}; {s}", .{ opts.whats_new, cells[2] }) else opts.whats_new;
    try lines.insert(table.? + 1, try std.fmt.allocPrint(r.a, "| {s} |", .{try std.mem.join(r.a, " | ", &cells)}));
    if (create) try state.privateDir(r, dir);
    for (kinds, reports, 0..) |kind, content, n| if (create or n == selected) {
        try state.atomicBytes(r, try reportPath(i, &.{ folder, try std.mem.concat(r.a, u8, &.{ kind, ".md" }) }), content);
    };
    state.atomicBytes(r, index_path, try std.mem.concat(r.a, u8, &.{ try std.mem.join(r.a, "\n", lines.items), "\n" })) catch |err| return r.fail("report saved but index update failed; inspect before retrying: {s}", .{r.diagnostic orelse try r.pathError("write", index_path, err)});
    @import("projects_watch.zig").recordSelfWrite(i);
    return std.fmt.allocPrint(r.a, "Added to projects/{s}/{s}.md\n", .{ folder, kinds[selected] });
}
