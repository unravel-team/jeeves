// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const spring = @import("spring_clean.zig");
const V = spring.V;
const field = spring.field;
const string = spring.string;
pub fn serverName(s: *spring.Scan, input: []const u8) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(s.i.r.a);
    var underscore = false;
    for (input) |c| {
        if (std.ascii.isAlphanumeric(c) or c >= 128) {
            try out.writer.writeByte(std.ascii.toLower(c));
            underscore = false;
        } else if (out.written().len > 0 and !underscore) {
            try out.writer.writeByte('_');
            underscore = true;
        }
    }
    const name = std.mem.trim(u8, out.written(), "_");
    return if (std.mem.startsWith(u8, name, "claude_ai_")) name[10..] else name;
}
fn skillName(input: []const u8) []const u8 {
    var name = std.mem.trim(u8, input, " \t\r\n");
    if (std.mem.startsWith(u8, name, "/")) name = name[1..];
    if (std.mem.indexOfScalar(u8, name, ':')) |at| name = name[at + 1 ..];
    return name;
}
fn score(s: *spring.Scan, name: []const u8, input: []const u8) !usize {
    var tool = input;
    if (std.mem.startsWith(u8, tool, "functions.")) tool = tool[10..];
    if (std.mem.startsWith(u8, tool, "tools.")) tool = tool[6..];
    const server = try serverName(s, name);
    if (std.mem.startsWith(u8, tool, "mcp__")) {
        if (std.mem.indexOf(u8, tool[5..], "__")) |at| {
            const observed = try serverName(s, tool[5 .. 5 + at]);
            if (std.mem.eql(u8, observed, server)) return 10000 + server.len;
            if (std.mem.startsWith(u8, observed, "plugin_") and std.mem.endsWith(u8, observed, try std.mem.concat(s.i.r.a, u8, &.{ "_", server }))) return server.len;
            return 0;
        }
    }
    for ([_][]const u8{ "mcp_", "mcp.", "mcp:", "" }) |prefix| {
        const candidate = if (std.mem.startsWith(u8, tool, prefix)) tool[prefix.len..] else tool;
        for ([_][]const u8{ "__", ".", ":", "_" }) |separator| {
            var at: usize = 0;
            while (std.mem.indexOfPos(u8, candidate, at, separator)) |end| {
                const observed = try serverName(s, candidate[0..end]);
                if (std.mem.eql(u8, observed, server)) return 1000 + server.len;
                if (std.mem.startsWith(u8, observed, "plugin_") and std.mem.endsWith(u8, observed, try std.mem.concat(s.i.r.a, u8, &.{ "_", server }))) return server.len;
                at = end + separator.len;
            }
        }
    }
    return 0;
}
fn addSkill(s: *spring.Scan, seen: *std.StringHashMap(void), name_: []const u8, stamp: []const u8) !void {
    const name = skillName(name_);
    if (name.len == 0 or seen.contains(name)) return;
    try s.use(try std.mem.concat(s.i.r.a, u8, &.{ "skill:", name }), stamp);
    try seen.put(name, {});
}
fn paths(s: *spring.Scan, seen: *std.StringHashMap(void), v: V, stamp: []const u8) anyerror!void {
    switch (v) {
        .string => |text| {
            var at: usize = 0;
            while (std.mem.indexOfPos(u8, text, at, "SKILL.md")) |end| {
                if (end > 0 and (text[end - 1] == '/' or text[end - 1] == '\\')) {
                    var start = end - 1;
                    while (start > 0 and std.mem.indexOfScalar(u8, "/\\ \t\r\n\"'`", text[start - 1]) == null) : (start -= 1) {}
                    if (start < end - 1) try addSkill(s, seen, text[start .. end - 1], stamp);
                }
                at = end + 8;
            }
        },
        .array => |items| for (items.items) |item| {
            try paths(s, seen, item, stamp);
        },
        .object => |obj| for (obj.values()) |item| {
            try paths(s, seen, item, stamp);
        },
        else => {},
    }
}
fn call(s: *spring.Scan, v: V, stamp: []const u8) !void {
    var name = string(field(v, "name"));
    if (name.len == 0) name = string(field(v, "toolName"));
    var input = field(v, "input");
    if (input == .null) input = field(v, "arguments");
    if (input == .null) input = field(v, "args");
    var seen = std.StringHashMap(void).init(s.i.r.a);
    if (std.mem.eql(u8, name, "Skill") or std.mem.eql(u8, name, "skill")) {
        var parts = std.mem.tokenizeAny(u8, string(field(input, "skill")), " \t\r\n");
        if (parts.next()) |skill| try addSkill(s, &seen, skill, stamp);
    }
    try paths(s, &seen, input, stamp);
    var server = string(field(v, "server"));
    if (server.len == 0) server = string(field(v, "server_label"));
    if (server.len == 0 and (std.mem.eql(u8, name, "mcp") or std.mem.eql(u8, name, "mcp_call") or std.mem.eql(u8, name, "mcp_tool_call"))) {
        server = string(field(input, "server"));
        if (server.len == 0) server = string(field(input, "serverName"));
    }
    if (field(v, "invocation") == .object) server = string(field(field(v, "invocation"), "server"));
    if (server.len > 0) try s.use(try std.mem.concat(s.i.r.a, u8, &.{ "mcp:", server }), stamp) else if (name.len > 0) try s.use(try std.mem.concat(s.i.r.a, u8, &.{ "tool:", name }), stamp);
}
pub fn record(s: *spring.Scan, v: V, stamp: []const u8) anyerror!void {
    switch (v) {
        .array => |items| for (items.items) |item| {
            try record(s, item, stamp);
        },
        .object => |obj| {
            const kind = string(field(v, "type"));
            for ([_][]const u8{ "tool_use", "toolCall", "function_call", "custom_tool_call", "mcp_tool_call", "mcp_tool_call_begin" }) |n| if (std.mem.eql(u8, kind, n)) {
                try call(s, v, stamp);
                break;
            };
            const calls = field(field(v, "nestedCalls"), "calls");
            if (calls == .array) for (calls.array.items) |item| {
                if (item == .object) try call(s, item, stamp);
            };
            if (std.mem.eql(u8, kind, "skill_load") or std.mem.eql(u8, kind, "skill_loaded") or std.mem.eql(u8, kind, "skill-load")) {
                var name = string(field(v, "name"));
                if (name.len == 0) name = string(field(v, "skill"));
                if (name.len > 0) try s.use(try std.mem.concat(s.i.r.a, u8, &.{ "skill:", skillName(name) }), stamp);
            }
            if (std.mem.eql(u8, string(field(v, "role")), "user") or std.mem.eql(u8, kind, "user")) {
                var text = (try @import("session_extract.zig").text(s.i.r, field(v, "content"))).value;
                if (text.len == 0) text = string(field(v, "text"));
                var parts = std.mem.tokenizeAny(u8, text, " \t\r\n");
                const first = parts.next() orelse "";
                var skill: []const u8 = "";
                if (std.mem.startsWith(u8, first, "/") and std.mem.indexOfScalar(u8, first[1..], '/') == null) skill = first;
                if (std.mem.indexOf(u8, text, "<command-name>")) |at| if (std.mem.indexOfPos(u8, text, at, "</command-name>")) |end| {
                    skill = std.mem.trim(u8, text[at + 14 .. end], " \t\r\n/");
                };
                const trimmed = std.mem.trimStart(u8, text, " \t\r\n");
                if (std.mem.startsWith(u8, trimmed, "<skill name=\"")) if (std.mem.indexOfScalar(u8, trimmed[13..], '"')) |end| {
                    skill = trimmed[13 .. 13 + end];
                };
                if (skill.len > 0) try s.use(try std.mem.concat(s.i.r.a, u8, &.{ "skill:", skillName(skill) }), stamp);
            }
            for (obj.keys(), obj.values()) |key, item| {
                var skip = false;
                for ([_][]const u8{ "input", "arguments", "args", "nestedCalls", "invocation" }) |n| {
                    if (std.mem.eql(u8, key, n)) skip = true;
                }
                if (!skip) try record(s, item, stamp);
            }
        },
        else => {},
    }
}
pub fn annotate(s: *spring.Scan, rows: *V, section: []const u8, complete: bool, skipped: usize) !void {
    const items = rows.array.items;
    const uses = try s.i.r.a.alloc(spring.Usage, items.len);
    @memset(uses, .{});
    const shared = try s.i.r.a.alloc(bool, items.len);
    @memset(shared, false);
    if (std.mem.eql(u8, section, "skills")) {
        for (items, uses) |row, *u| u.* = s.usage.get(try std.mem.concat(s.i.r.a, u8, &.{ "skill:", string(field(row, "name")) })) orelse .{};
    } else {
        var it = s.usage.iterator();
        while (it.next()) |entry| {
            const key = entry.key_ptr.*;
            if (!std.mem.startsWith(u8, key, "tool:") and !std.mem.startsWith(u8, key, "mcp:")) continue;
            const tool = if (std.mem.startsWith(u8, key, "mcp:")) try std.mem.concat(s.i.r.a, u8, &.{ "mcp__", key[4..], "__call" }) else key[5..];
            const scores = try s.i.r.a.alloc(usize, items.len);
            @memset(scores, 0);
            var best: usize = 0;
            var winners: usize = 0;
            for (items, scores) |row, *sc| {
                const names = field(row, "names");
                for (names.array.items) |name| sc.* = @max(sc.*, try score(s, string(name), tool));
                if (sc.* > best) {
                    best = sc.*;
                    winners = 1;
                } else if (sc.* > 0 and sc.* == best) winners += 1;
            }
            for (scores, uses, shared) |sc, *u, *sh| if (sc > 0 and sc == best) {
                u.count += entry.value_ptr.count;
                if (entry.value_ptr.last_used) |last| if (u.last_used == null or std.mem.lessThan(u8, u.last_used.?, last)) {
                    u.last_used = last;
                };
                if (winners > 1) sh.* = true;
            };
        }
    }
    for (items, uses, shared) |*row, *u, sh| {
        u.status = if (complete) (if (skipped > 0) "complete_with_skips" else "complete") else if (u.count == 0) "unknown" else "partial";
        if (complete) {
            if (skipped > 0) {
                u.records_skipped = skipped;
                try spring.appendFlag(s.i, row, "usage_records_skipped");
            }
            if (u.count == 0) try spring.appendFlag(s.i, row, "no_observed_usage_in_window");
        } else try spring.appendFlag(s.i, row, if (u.count == 0) "usage_unknown" else "usage_partial");
        if (sh) try spring.appendFlag(s.i, row, "usage_shared_between_configurations");
        var value = try @import("json_order.zig").record(s.i.r.a, u.*);
        // Go omits optional usage evidence fields rather than emitting null.
        if (u.last_used == null) _ = value.object.orderedRemove("last_used");
        if (u.records_skipped == null) _ = value.object.orderedRemove("records_skipped");
        try row.object.put(s.i.r.a, "usage", value);
        @import("json_order.zig").object(row);
    }
}
