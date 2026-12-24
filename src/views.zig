// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const tasks = @import("tasks.zig");
const table = @import("table.zig");

const Detail = tasks.Detail;
fn detail(i: Instance, cache: *std.StringHashMap(Detail), id: []const u8) !Detail {
    if (cache.get(id)) |d| return d;
    const shown = (try tasks.show(i, i.config.tools.br, id)) orelse return i.r.fail("unexpected Beads show response for {s}", .{id});
    try cache.put(id, shown);
    return shown;
}
fn projectLine(i: Instance, description: []const u8) !?[]const u8 {
    var lines = std.mem.splitScalar(u8, description, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "Project:")) continue;
        var words = std.mem.tokenizeAny(u8, line[8..], " \t\r\n");
        const path = words.next() orelse return "";
        // Resolve lexical dot components without consulting the filesystem.
        const cleaned = try std.fs.path.resolvePosix(i.r.a, &.{ "/", path });
        const base = std.fs.path.basename(cleaned);
        const parent = std.fs.path.dirname(cleaned) orelse return base;
        const repo = std.fs.path.basename(parent);
        const org = std.fs.path.dirname(parent) orelse return base;
        const src = std.fs.path.dirname(org) orelse return base;
        if (std.mem.eql(u8, std.fs.path.basename(src), "src") and std.mem.startsWith(u8, base, repo) and base.len > repo.len and base[repo.len] == '.') return repo;
        return base;
    }
    return null;
}
pub fn tasksTable(i: Instance, width: usize) ![]const u8 {
    const a = i.r.a;
    var cache: std.StringHashMap(Detail) = .init(a);
    const owners = try tasks.loadOwners(i, &cache);
    const t = try tasks.queryWithOwners(i, owners, true);
    var output: std.Io.Writer.Allocating = .init(a);
    const out = &output.writer;
    inline for (.{ "ready", "active", "inbox" }, .{ "Ready", "Active", "Inbox" }) |field, heading| {
        try out.print("\n{f}\n", .{i.r.color.paint(.bold, heading)});
        const items = @field(t, field);
        if (items.len == 0) try i.r.color.write(out, .dim, "  (none)\n") else {
            var rows: std.array_list.Managed([]const []const u8) = .init(a);
            for (items) |item| {
                var who = tasks.owner(item.id, owners);
                if (who.len == 0) who = if (item.assignee.len == 0 or std.mem.eql(u8, item.assignee, i.main_actor)) "main" else item.assignee;
                const d: Detail = if (item.description) |description|
                    .{ .id = item.id, .description = description, .parent = item.parent, .issue_type = item.issue_type }
                else
                    try detail(i, &cache, item.id);
                var project = try projectLine(i, d.description);
                const parent_id = if (item.parent.len > 0) item.parent else d.parent;
                if (project == null and parent_id.len != 0) {
                    const parent = try detail(i, &cache, parent_id);
                    if (std.mem.eql(u8, parent.issue_type, "epic")) project = try projectLine(i, parent.description);
                }
                const row = try a.alloc([]const u8, 5);
                row[0] = try table.cell(a, item.id);
                row[1] = try table.cell(a, item.title);
                row[2] = try table.cell(a, who);
                row[3] = try table.cell(a, project orelse "");
                if (row[3].len == 0) row[3] = "-";
                if (@max(table.columns(row[0]), table.columns(row[2]), table.columns(row[3])) + 4 > width) return i.r.fail("cannot fit an unbroken task ID or owner or project in {d} columns; widen the terminal or use --json", .{width});
                const labels = item.labels orelse &.{};
                const safe = try a.alloc([]const u8, labels.len);
                for (labels, safe) |label, *s| s.* = try table.cell(a, label);
                row[4] = try std.mem.join(a, "\n", safe);
                try rows.append(row);
            }
            try table.render(a, &.{ "ID", "TITLE", "OWNER", "PROJECT", "LABELS" }, rows.items, width, 1, &.{ 0, 2, 3, 4 }, i.r.color, &.{ .cyan, .plain, .cyan, .cyan, .dim }, out);
        }
    }
    return output.written();
}

pub fn decisionTable(i: Instance, items: []const @import("overview.zig").Task, width: usize) ![]const u8 {
    const a = i.r.a;
    var output: std.Io.Writer.Allocating = .init(a);
    if (items.len == 0) {
        try output.writer.print("{f}\n", .{i.r.color.paint(.green, "No matching tasks.")});
        return output.written();
    }
    var rows: std.array_list.Managed([]const []const u8) = .init(a);
    for (items) |item| {
        const row = try a.alloc([]const u8, 5);
        row[0] = try table.cell(a, item.id);
        row[1] = try table.cell(a, item.title);
        row[2] = try table.cell(a, item.coordinator);
        row[3] = try table.cell(a, item.project orelse "-");
        row[4] = try table.cell(a, try std.mem.join(a, "\n", item.groups));
        if (@max(table.columns(row[0]), table.columns(row[2]), table.columns(row[3])) + 4 > width) return i.r.fail("cannot fit an unbroken task ID or owner or project in {d} columns; widen the terminal or use --json", .{width});
        try rows.append(row);
    }
    try table.render(a, &.{ "ID", "TITLE", "OWNER", "PROJECT", "STATE" }, rows.items, width, 1, &.{ 0, 2, 3, 4 }, i.r.color, &.{ .cyan, .plain, .cyan, .cyan, .yellow }, &output.writer);
    return output.written();
}

pub fn statusTable(i: Instance, status: @import("start.zig").Status, width: usize) ![]const u8 {
    const a = i.r.a;
    var rows: std.array_list.Managed([]const []const u8) = .init(a);
    const Add = struct {
        fn row(allocator: std.mem.Allocator, list: *std.array_list.Managed([]const []const u8), label: []const u8, value: []const u8) !void {
            const pair = try allocator.alloc([]const u8, 2);
            pair[0] = try std.mem.concat(allocator, u8, &.{ label, ":" });
            pair[1] = try table.cell(allocator, value);
            try list.append(pair);
        }
    };
    try Add.row(a, &rows, "Terminal", try status.terminal.display(i));
    try Add.row(a, &rows, "Terminal selection", status.terminal_reason);
    for ([_]?@import("start.zig").Receipt{ status.manager, status.recorded_manager }, [_][]const u8{ "Manager", "Recorded manager" }) |receipt, label| {
        if (receipt) |v| {
            try Add.row(a, &rows, label, v.phase);
            inline for (.{ "session", "window", "block", "PID", "cwd" }, .{ "session_id", "window_id", "block_id", "pid", "cwd" }) |suffix, field| {
                const value = @field(v, field);
                const text = if (@TypeOf(value) == i32) try std.fmt.allocPrint(a, "{d}", .{value}) else value;
                try Add.row(a, &rows, try std.fmt.allocPrint(a, "{s} {s}", .{ label, suffix }), text);
            }
        } else try Add.row(a, &rows, label, "none");
    }
    if (status.heartbeat) |h| {
        try Add.row(a, &rows, "Heartbeat enabled", if (h.enabled) "true" else "false");
        try Add.row(a, &rows, "Heartbeat PID", try std.fmt.allocPrint(a, "{d}", .{h.pid}));
        try Add.row(a, &rows, "Heartbeat session", h.session_id);
        try Add.row(a, &rows, "Heartbeat block", h.block_id);
        var checked: []const u8 = "unknown";
        if (h.checked_at > 0) {
            checked = try @import("util").rfc3339.formatTime(i.r, @intFromFloat(h.checked_at));
        }
        try Add.row(a, &rows, "Heartbeat checked", checked);
        try Add.row(a, &rows, "Heartbeat ready / active", try std.fmt.allocPrint(a, "{d} / {d}", .{ h.ready, h.active }));
        if (h.@"error") |err| if (err.len != 0) {
            try Add.row(a, &rows, "Heartbeat error", err);
        };
    } else try Add.row(a, &rows, "Heartbeat", "none");
    try Add.row(a, &rows, "Note", status.note);
    var output: std.Io.Writer.Allocating = .init(a);
    try table.render(a, &.{ "STATUS", "VALUE" }, rows.items, width, 1, &.{}, i.r.color, &.{ .cyan, .status }, &output.writer);
    return output.written();
}
