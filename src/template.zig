// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Runtime = @import("runtime.zig").Runtime;

/// The bundled templates use field substitution and nested if/else blocks.
/// Deliberately not a general Go template engine.
pub fn render(r: *Runtime, source: []const u8, values: std.StringHashMap([]const u8)) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(r.a);
    var at: usize = 0;
    const Frame = struct { parent: bool, condition: bool };
    var stack: std.array_list.Managed(Frame) = .init(r.a);
    var enabled = true;
    while (std.mem.indexOfPos(u8, source, at, "{{")) |begin| {
        if (enabled) try out.writer.writeAll(source[at..begin]);
        const end = std.mem.indexOfPos(u8, source, begin + 2, "}}") orelse return error.InvalidTemplate;
        const tag = std.mem.trim(u8, source[begin + 2 .. end], " \t\n");
        if (std.mem.startsWith(u8, tag, "if ")) {
            const expr = tag[3..];
            const condition = if (std.mem.startsWith(u8, expr, "eq .")) blk: {
                var words = std.mem.tokenizeScalar(u8, expr[4..], ' ');
                const key = words.next() orelse return error.InvalidTemplate;
                const expected = std.mem.trim(u8, words.next() orelse return error.InvalidTemplate, "\"");
                break :blk std.mem.eql(u8, values.get(key) orelse return error.MissingTemplateField, expected);
            } else (values.get(std.mem.trimStart(u8, expr, ".")) orelse return error.MissingTemplateField).len != 0;
            try stack.append(.{ .parent = enabled, .condition = condition });
            enabled = enabled and condition;
        } else if (std.mem.eql(u8, tag, "else")) {
            if (stack.items.len == 0) return error.InvalidTemplate;
            const frame = stack.items[stack.items.len - 1];
            enabled = frame.parent and !frame.condition;
        } else if (std.mem.eql(u8, tag, "end")) {
            const frame = stack.pop() orelse return error.InvalidTemplate;
            enabled = frame.parent;
        } else if (enabled) try out.writer.writeAll(values.get(std.mem.trimStart(u8, tag, ".")) orelse return error.MissingTemplateField);
        at = end + 2;
    }
    if (stack.items.len != 0) return error.InvalidTemplate;
    if (enabled) try out.writer.writeAll(source[at..]);
    return out.written();
}
fn plainWord(s: []const u8) bool {
    for (s) |c| if (!std.ascii.isAlphanumeric(c) and std.mem.indexOfScalar(u8, "_./-:@+,", c) == null) return false;
    return s.len != 0;
}

pub fn fishQuote(r: *Runtime, s: []const u8) ![]const u8 {
    if (plainWord(s)) return s;
    var out: std.Io.Writer.Allocating = .init(r.a);
    try out.writer.writeByte('\'');
    for (s) |c| {
        if (c == '\'' or c == '\\') try out.writer.writeByte('\\');
        try out.writer.writeByte(c);
    }
    try out.writer.writeByte('\'');
    return out.written();
}
pub fn shellQuote(r: *Runtime, s: []const u8) ![]const u8 {
    if (plainWord(s)) return s;
    var out: std.Io.Writer.Allocating = .init(r.a);
    try out.writer.writeByte('\'');
    for (s) |c| if (c == '\'') try out.writer.writeAll("'\\''") else try out.writer.writeByte(c);
    try out.writer.writeByte('\'');
    return out.written();
}
