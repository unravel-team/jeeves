// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Str = []const u8;
const Instance = @import("instance.zig").Instance;
const eql = std.mem.eql;
const tasks = @import("tasks.zig");
const Task = struct { id: Str, title: Str, status: Str, assignee: Str, owner: Str, project: ?Str, labels: []const Str, groups: []const Str, updated_at: ?Str };
const Worker = struct { name: Str, task_id: Str, role: @import("workers.zig").Role, agent: Str, coordinator: Str, read_only: bool, phase: Str, live: Str, backend: Str, host_id: ?Str, session_id: Str, window_id: Str, block_id: Str };
const Overview = struct { status: Str = "ok", schema: u8 = 1, observed_at: Str, tasks: []Task, workers: []Worker, warnings: []const Str };
pub fn project(labels: []const Str) ?Str {
    var found: ?Str = null;
    for (labels) |label| if (std.mem.startsWith(u8, label, "project:")) {
        if (found != null or label.len == 8) return null;
        found = label[8..];
    };
    return found;
}
const groups = [_]Str{ "needs-you", "needs-review", "active", "ready", "inbox" };
fn rank(t: Task) usize {
    for (groups, 0..) |g, n| if (eql(u8, t.groups[0], g)) return n;
    unreachable;
}
fn before(_: void, a: Task, b: Task) bool {
    return if (rank(a) == rank(b)) std.mem.lessThan(u8, a.id, b.id) else rank(a) < rank(b);
}
fn workerBefore(_: void, a: Worker, b: Worker) bool {
    return if (eql(u8, a.task_id, b.task_id)) std.mem.lessThan(u8, a.name, b.name) else std.mem.lessThan(u8, a.task_id, b.task_id);
}
pub fn run(i: Instance) !Overview {
    const a = i.r.a;
    const owners = try tasks.ownerMap(i, try tasks.br(i, &.{ "list", "--type", "epic", "--status", "all", "--limit", "0" }), null);
    var rows: std.array_list.Managed(Task) = .init(a);
    var ids = std.StringHashMap(usize).init(a);
    const queries = [_][]const Str{
        &.{ "list", "--label", "jeeves:needs-you", "--status", "all", "--limit", "0" },
        &.{ "list", "--label", "jeeves:needs-review", "--status", "all", "--limit", "0" },
        &.{ "list", "--status", "in_progress", "--limit", "0" },
        &.{ "ready", "--label", "jeeves:ready", "--unassigned", "--limit", "0" },
        &.{ "list", "--label", "jeeves:inbox", "--status", "open", "--limit", "0" },
    };
    for (groups, queries) |group, query| {
        if (i.deputy.len != 0 and eql(u8, group, "inbox")) continue;
        for (try tasks.br(i, query)) |issue| {
            if (issue.id.len == 0 or issue.status.len == 0) return i.r.fail("invalid: missing ledger issue ID or status", .{});
            const owner = tasks.owner(issue.id, owners);
            if (eql(u8, issue.status, "closed") or (i.deputy.len != 0 and !eql(u8, i.deputy, owner))) continue;
            const slot = try ids.getOrPut(issue.id);
            if (!slot.found_existing) {
                slot.value_ptr.* = rows.items.len;
                const labels = issue.labels orelse &.{};
                try rows.append(.{ .id = issue.id, .title = issue.title, .assignee = issue.assignee, .owner = owner, .project = project(labels), .status = issue.status, .updated_at = issue.updated_at, .labels = labels, .groups = &.{} });
            }
            const row = &rows.items[slot.value_ptr.*];
            if (row.groups.len == 0 or !eql(u8, row.groups[row.groups.len - 1], group)) row.groups = try std.mem.concat(a, Str, &.{ row.groups, &.{group} });
        }
    }
    std.mem.sort(Task, rows.items, {}, before);
    var workers: std.array_list.Managed(Worker) = .init(a);
    var warnings: std.array_list.Managed(Str) = .init(a);
    for (try @import("workers.zig").list(i)) |w| {
        if (i.deputy.len != 0 and !eql(u8, tasks.owner(w.task_id, owners), i.deputy)) continue;
        if (eql(u8, w.live, "unknown") or (eql(u8, w.backend, "rex") and w.host_id == null)) try warnings.append(try std.fmt.allocPrint(a, "unavailable: cannot verify terminal for {s}", .{w.name}));
        try workers.append(.{ .name = w.name, .task_id = w.task_id, .role = w.role, .agent = w.agent.program, .coordinator = w.coordinator, .read_only = w.read_only, .phase = w.phase, .live = w.live, .backend = w.backend, .host_id = w.host_id, .session_id = w.session_id, .window_id = w.window_id, .block_id = w.block_id });
    }
    std.mem.sort(Worker, workers.items, {}, workerBefore);
    return .{ .observed_at = try @import("util").rfc3339.formatTime(i.r, @intFromFloat(i.r.now())), .tasks = rows.items, .workers = workers.items, .warnings = warnings.items };
}
