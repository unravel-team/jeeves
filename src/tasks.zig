// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;

pub const Issue = struct {
    status: []const u8 = "",
    id: []const u8 = "",
    issue_type: []const u8 = "",
    assignee: []const u8 = "",
    title: []const u8 = "",
    description: ?[]const u8 = null,
    parent: []const u8 = "",
    updated_at: ?[]const u8 = null,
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
        if (v.labels) |s| {
            try j.objectField("labels");
            try j.write(s);
        }
        try j.endObject();
    }
};
pub const Tasks = struct { ready: []Issue, active: []Issue, inbox: []Issue };

pub const Comment = struct { author: []const u8 = "", created_at: []const u8 = "", text: []const u8 };
pub const Detail = struct { labels: ?[]const []const u8 = null, id: []const u8 = "", title: []const u8 = "", updated_at: []const u8 = "", comments: []const Comment = &.{}, description: []const u8 = "", parent: []const u8 = "", issue_type: []const u8 = "", status: []const u8 = "" };

// A successful command need not have returned the one requested issue.
pub fn show(i: Instance, ledger: []const u8, id: []const u8) !?Detail {
    const json = std.mem.trim(u8, try i.command(ledger, &.{ "show", id, "--json" }), " \t\r\n");
    const issue = if (json.len > 0 and json[0] == '{') try i.r.json(Detail, json) else blk: {
        const rows = try i.r.json([]Detail, json);
        if (rows.len != 1) return null;
        break :blk rows[0];
    };
    return if (id.len > 0 and std.mem.eql(u8, id, issue.id)) issue else null;
}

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
        if (item.labels) |s| if (s.len == 0) {
            item.labels = null;
        };
    }
    return items;
}

pub const Owners = std.StringHashMap([]const u8);
pub fn owners(i: Instance) !Owners {
    return loadOwners(i, null);
}
pub fn loadOwners(i: Instance, details: ?*std.StringHashMap(Detail)) !Owners {
    return ownerMap(i, try br(i, &.{ "list", "--type", "epic", "--status", "all" }), details);
}
pub fn ownerMap(i: Instance, items: []Issue, details: ?*std.StringHashMap(Detail)) !Owners {
    var result: Owners = .init(i.r.a);
    for (items) |epic| {
        if (details) |cache| if (epic.description) |description| {
            try cache.put(epic.id, .{ .id = epic.id, .description = description, .parent = epic.parent, .issue_type = epic.issue_type });
        };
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
    return queryWithOwners(i, try owners(i), false);
}

fn list(i: Instance, args: []const []const u8) ![]Issue {
    return if (args.len == 0) &.{} else br(i, args);
}
/// The caller read the owners first, so Beads is up to date and these only read.
pub fn queryWithOwners(i: Instance, map: Owners, all_active: bool) !Tasks {
    const active: []const []const u8 = if (all_active) &.{ "list", "--status", "in_progress", "--limit", "0" } else &.{ "list", "--status", "in_progress", "--assignee", i.config.identity.actor };
    const inbox: []const []const u8 = if (i.deputy.len == 0) &.{ "list", "--label", "jeeves:inbox", "--status", "open" } else &.{};
    const found = try @import("parallel.zig").map(i, []const []const u8, []Issue, &.{ &.{ "ready", "--label", "jeeves:ready", "--unassigned" }, active, inbox }, list);
    return .{ .ready = try scoped(i, found[0], map), .active = if (all_active) found[1] else try scoped(i, found[1], map), .inbox = found[2] };
}
