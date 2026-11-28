// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;

pub const Issue = struct {
    id: []const u8 = "",
    issue_type: []const u8 = "",
    assignee: []const u8 = "",
    title: []const u8 = "",
    description: []const u8 = "",
    parent: []const u8 = "",
    updated_at: ?[]const u8 = null,
    defer_until: ?[]const u8 = null,
    labels: ?[]const []const u8 = null,
    pub fn jsonStringify(v: Issue, j: *std.json.Stringify) !void {
        try j.beginObject();
        inline for (.{ "id", "issue_type", "assignee", "title" }) |field| {
            try j.objectField(field);
            try j.write(@field(v, field));
        }
        if (v.updated_at) |s| {
            try j.objectField("updated_at");
            try j.write(s);
        }
        if (v.defer_until) |s| {
            try j.objectField("defer_until");
            try j.write(s);
        }
        if (v.labels) |s| {
            try j.objectField("labels");
            try j.write(s);
        }
        try j.endObject();
    }
};
pub const Tasks = struct { ready: []Issue, active: []Issue, inbox: []Issue, revisit: []Issue };

pub fn br(i: Instance, args: []const []const u8) ![]Issue {
    const a = i.r.a;
    const argv = try std.mem.concat(a, []const u8, &.{ args, &.{"--json"} });
    const json = std.mem.trim(u8, try i.command(i.config.tools.br, argv), " \t\r\n");
    const items = if (json.len > 0 and json[0] == '{') blk: {
        const Wrapper = struct { issues: ?[]Issue = null };
        break :blk (try i.r.json(Wrapper, json)).issues orelse return i.r.fail("unexpected Beads ready/list response", .{});
    } else i.r.json([]Issue, json) catch return i.r.fail("unexpected Beads ready/list response", .{});
    for (items) |*item| {
        if (item.updated_at) |s| if (s.len == 0) {
            item.updated_at = null;
        };
        if (item.defer_until) |s| if (s.len == 0) {
            item.defer_until = null;
        };
        if (item.labels) |s| if (s.len == 0) {
            item.labels = null;
        };
    }
    return items;
}

pub const Owners = std.StringHashMap([]const u8);
pub fn owners(i: Instance) !Owners {
    var result: Owners = .init(i.r.a);
    for (try br(i, &.{ "list", "--type", "epic", "--status", "all" })) |epic| {
        for (epic.labels orelse &.{}) |label| {
            if (!std.mem.startsWith(u8, label, "jeeves:deputy:")) continue;
            const name = label["jeeves:deputy:".len..];
            try @import("instance.zig").validDeputy(i.r, name);
            if (result.get(epic.id)) |previous| if (!std.mem.eql(u8, previous, name)) return i.r.fail("conflicting owners on {s}", .{epic.id});
            try result.put(epic.id, name);
        }
    }
    return result;
}
pub fn owner(id: []const u8, map: Owners) []const u8 {
    var best: usize = 0;
    var result: []const u8 = "";
    var it = map.iterator();
    while (it.next()) |entry| {
        const epic = entry.key_ptr.*;
        if (epic.len > best and (std.mem.eql(u8, id, epic) or (std.mem.startsWith(u8, id, epic) and id.len > epic.len and id[epic.len] == '.'))) {
            best = epic.len;
            result = entry.value_ptr.*;
        }
    }
    return result;
}
fn scoped(i: Instance, items: []Issue, map: Owners) ![]Issue {
    var result: std.array_list.Managed(Issue) = .init(i.r.a);
    for (items) |item| if (std.mem.eql(u8, owner(item.id, map), i.deputy)) {
        try result.append(item);
    };
    return result.items;
}
pub fn query(i: Instance) !Tasks {
    const ready = try br(i, &.{ "ready", "--label", "jeeves:ready", "--unassigned" });
    const active = try br(i, &.{ "list", "--status", "in_progress", "--assignee", i.config.identity.actor });
    const inbox = if (i.deputy.len == 0) try br(i, &.{ "list", "--label", "jeeves:inbox", "--status", "open" }) else try i.r.a.alloc(Issue, 0);
    const tracked = try br(i, &.{ "list", "--label", "jeeves:track", "--status", "deferred" });
    const map = try owners(i);
    var revisit: std.array_list.Managed(Issue) = .init(i.r.a);
    const now = std.Io.Timestamp.now(i.r.io, .real).nanoseconds;
    for (tracked) |item| {
        const due = item.defer_until orelse continue;
        if (!std.mem.eql(u8, owner(item.id, map), i.deputy)) continue;
        const stamp = timestamp(due) catch return i.r.fail("invalid defer_until on {s}", .{item.id});
        if (stamp <= now) try revisit.append(item);
    }
    return .{ .ready = try scoped(i, ready, map), .active = try scoped(i, active, map), .inbox = inbox, .revisit = revisit.items };
}

fn number(s: []const u8) !i64 {
    for (s) |c| if (!std.ascii.isDigit(c)) return error.InvalidTimestamp;
    return std.fmt.parseInt(i64, s, 10) catch error.InvalidTimestamp;
}

// RFC3339 with nanosecond fractions and signed offsets; no date library needed.
pub fn timestamp(s: []const u8) !i128 {
    if (s.len < 19) return error.InvalidTimestamp;
    // time.Parse also accepts a one-digit hour and comma fractions.
    const colon: usize = if (s[12] == ':') 12 else 13;
    if (s.len < colon + 7 or s[4] != '-' or s[7] != '-' or s[10] != 'T' or s[colon] != ':' or s[colon + 3] != ':') return error.InvalidTimestamp;
    const year = try number(s[0..4]);
    const month = try number(s[5..7]);
    const day = try number(s[8..10]);
    const hour = try number(s[11..colon]);
    const minute = try number(s[colon + 1 .. colon + 3]);
    const second = try number(s[colon + 4 .. colon + 6]);
    if (month < 1 or month > 12 or day < 1 or hour > 23 or minute > 59 or second > 59) return error.InvalidTimestamp;
    if (day > std.time.epoch.getDaysInMonth(@intCast(year), @fromBackingInt(@intCast(month)))) return error.InvalidTimestamp;
    const y = year - 1;
    var days = 365 * y + @divFloor(y, 4) - @divFloor(y, 100) + @divFloor(y, 400) - 719162;
    var m: u4 = 1;
    while (m < month) : (m += 1) days += std.time.epoch.getDaysInMonth(@intCast(year), @fromBackingInt(@intCast(m)));
    days += day - 1;
    var at: usize = colon + 6;
    var nanos: i128 = 0;
    if (s[at] == '.' or s[at] == ',') {
        at += 1;
        const start = at;
        while (at < s.len and std.ascii.isDigit(s[at])) : (at += 1) {
            if (at - start < 9) nanos = nanos * 10 + (s[at] - '0');
        }
        if (at == start) return error.InvalidTimestamp;
        var digits = @min(at - start, 9);
        while (digits < 9) : (digits += 1) nanos *= 10;
    }
    var offset: i64 = 0;
    const zone = s[at..];
    if (!std.mem.eql(u8, zone, "Z")) {
        if (zone.len != 6 or (zone[0] != '+' and zone[0] != '-') or zone[3] != ':') return error.InvalidTimestamp;
        const h = try number(zone[1..3]);
        const min = try number(zone[4..6]);
        if (h > 24 or min > 60) return error.InvalidTimestamp;
        offset = (h * 60 + min) * 60;
        if (zone[0] == '-') offset = -offset;
    }
    return @as(i128, days * 86400 + hour * 3600 + minute * 60 + second - offset) * 1_000_000_000 + nanos;
}
