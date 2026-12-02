// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Runtime = @import("runtime.zig").Runtime;
const V = std.json.Value;

pub fn field(v: V, key: []const u8) V {
    return if (v == .object) v.object.get(key) orelse .null else .null;
}
pub fn string(v: V) []const u8 {
    return if (v == .string) v.string else "";
}
pub fn text(r: *Runtime, content: V) !struct { value: []const u8, tool: bool } {
    if (content == .string) return .{ .value = content.string, .tool = false };
    var parts: std.array_list.Managed([]const u8) = .init(r.a);
    var tool = false;
    if (content == .array) for (content.array.items) |b| {
        const kind = string(field(b, "type"));
        if (std.mem.eql(u8, kind, "tool_use") or std.mem.eql(u8, kind, "toolCall")) tool = true;
        if (std.mem.eql(u8, kind, "text")) try parts.append(string(field(b, "text")));
    };
    return .{ .value = try std.mem.join(r.a, "\n", parts.items), .tool = tool };
}
