// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const tasks = @import("tasks.zig");
const table = @import("table.zig");

const Detail = struct { id: []const u8 = "", description: []const u8 = "", parent: []const u8 = "", issue_type: []const u8 = "" };
fn detail(i: Instance, cache: *std.StringHashMap(Detail), id: []const u8) !Detail {
    if (cache.get(id)) |d| return d;
    const shown = try i.r.json([]Detail, try i.command(i.config.tools.br, &.{ "show", id, "--json" }));
    if (shown.len != 1 or !std.mem.eql(u8, shown[0].id, id)) return i.r.fail("unexpected Beads show response for {s}", .{id});
    try cache.put(id, shown[0]);
    return shown[0];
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
    var t = try tasks.query(i);
    t.active = try tasks.br(i, &.{ "list", "--status", "in_progress", "--limit", "0" });
    const owners = try tasks.owners(i);
    var cache: std.StringHashMap(Detail) = .init(a);
    var output: std.Io.Writer.Allocating = .init(a);
    const out = &output.writer;
    inline for (.{ "ready", "active", "inbox", "revisit" }, .{ "Ready", "Active", "Inbox", "Revisit" }) |field, heading| {
        try out.print("\n{s}\n", .{heading});
        const items = @field(t, field);
        if (items.len == 0) try out.writeAll("  (none)\n") else {
            var rows: std.array_list.Managed([]const []const u8) = .init(a);
            for (items) |item| {
                var who = tasks.owner(item.id, owners);
                if (who.len == 0) who = if (item.assignee.len == 0 or std.mem.eql(u8, item.assignee, i.main_actor)) "main" else item.assignee;
                const d: Detail = if (item.description.len != 0)
                    .{ .id = item.id, .description = item.description, .parent = item.parent, .issue_type = item.issue_type }
                else
                    try detail(i, &cache, item.id);
                var project = try projectLine(i, d.description);
                if (project == null and d.parent.len != 0) {
                    const parent = try detail(i, &cache, d.parent);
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
            try table.render(a, &.{ "ID", "TITLE", "OWNER", "PROJECT", "LABELS" }, rows.items, width, 1, &.{ 0, 2, 3, 4 }, out);
        }
    }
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
            const epoch: std.time.epoch.EpochSeconds = .{ .secs = @intFromFloat(h.checked_at) };
            const year_day = epoch.getEpochDay().calculateYearDay();
            const month_day = year_day.calculateMonthDay();
            const day = epoch.getDaySeconds();
            checked = try std.fmt.allocPrint(a, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}Z", .{ year_day.year, @backingInt(month_day.month), @as(u8, month_day.day_index) + 1, day.getHoursIntoDay(), day.getMinutesIntoHour(), day.getSecondsIntoMinute() });
        }
        try Add.row(a, &rows, "Heartbeat checked", checked);
        try Add.row(a, &rows, "Heartbeat ready / active", try std.fmt.allocPrint(a, "{d} / {d}", .{ h.ready, h.active }));
        if (h.@"error") |err| if (err.len != 0) {
            try Add.row(a, &rows, "Heartbeat error", err);
        };
    } else try Add.row(a, &rows, "Heartbeat", "none");
    try Add.row(a, &rows, "Note", status.note);
    var output: std.Io.Writer.Allocating = .init(a);
    try table.render(a, &.{ "STATUS", "VALUE" }, rows.items, width, 1, &.{}, &output.writer);
    return output.written();
}
