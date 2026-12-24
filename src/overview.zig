// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Str = []const u8;
const Instance = @import("instance.zig").Instance;
const eql = std.mem.eql;
const tasks = @import("tasks.zig");
pub const Task = struct { id: Str, coordinator: Str, title: Str, status: Str, assignee: Str, owner: Str, project: ?Str, labels: []const Str, groups: []const Str, updated_at: ?Str };
const progress = @import("progress.zig");
const parallel = @import("parallel.zig");
const runs = @import("workers.zig");
const Worker = struct { agent_session_id: Str, cwd: Str, pid: ?i32, model: Str, attached: bool, generation: u64, resumable: bool, progress_age: f64, suspect: Str, attention_state: Str, name: Str, task_id: Str, role: runs.Role, agent: Str, coordinator: Str, read_only: bool, phase: Str, live: Str, backend: Str, host_id: ?Str, session_id: Str, window_id: Str, block_id: Str };
const Health = struct { manager: Str, deputies: usize = 0, running: usize = 0, unknown: usize = 0 };
const Coordinator = struct { name: Str, role: Str, agent: Str, model: Str, pid: i32, cwd: Str, phase: Str, live: Str = "running", backend: Str = "rex", host_id: Str, session_id: Str, window_id: Str, block_id: Str };
const Coordinators = std.array_list.Managed(Coordinator);
const Liveness = struct { state: Str, coordinator: ?Coordinator = null };
fn live(i: Instance, _: void) !Liveness {
    const guard = i.r.guardDiagnostic();
    defer guard.deinit();
    const inspection = @import("start.zig").inspect(i) catch return .{ .state = "unknown" };
    const rec = inspection.manager orelse return .{ .state = "offline" };
    const deputy = i.deputy.len != 0;
    const agent = if (deputy) i.config.agents.deputy else i.config.agents.manager;
    return .{ .state = "running", .coordinator = .{ .name = i.config.identity.name, .role = if (deputy) "deputy" else "manager", .agent = agent.program, .model = @import("agents.zig").model(agent), .pid = rec.pid, .cwd = rec.cwd, .phase = rec.phase, .host_id = inspection.host_id, .session_id = rec.session_id, .window_id = rec.window_id, .block_id = rec.block_id } };
}
fn deputyLive(i: Instance, name: Str) !Liveness {
    return live(try @import("instance.zig").deputyScope(i, name), {});
}
fn health(i: Instance, manager: Liveness, owners: tasks.Owners, coordinators: *Coordinators) !Health {
    var result = Health{ .manager = manager.state };
    if (manager.coordinator) |c| try coordinators.append(c);
    if (i.deputy.len != 0) return result;
    var seen = std.StringHashMap(void).init(i.r.a);
    var names: std.array_list.Managed(Str) = .init(i.r.a);
    var it = owners.valueIterator();
    while (it.next()) |name| {
        if (!(try seen.getOrPut(name.*)).found_existing) try names.append(name.*);
    }
    for (try parallel.map(i, Str, Liveness, names.items, deputyLive)) |deputy| {
        result.deputies += 1;
        if (deputy.coordinator) |c| try coordinators.append(c);
        if (eql(u8, deputy.state, "running")) result.running += 1;
        if (eql(u8, deputy.state, "unknown")) result.unknown += 1;
    }
    return result;
}
const Overview = struct { coordinators: []Coordinator, health: Health, status: Str = "ok", schema: u8 = 1, observed_at: Str, tasks: []Task, workers: []Worker, warnings: []const Str };
pub fn project(labels: []const Str) ?Str {
    var found: ?Str = null;
    for (labels) |label| if (std.mem.startsWith(u8, label, "project:")) {
        if (found != null or label.len == 8) return null;
        found = label[8..];
    };
    return found;
}
const groups = [_]Str{ "needs-you", "needs-review", "active", "ready", "inbox", "inventory" };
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
const Query = struct { group: Str, argv: []const Str };
const queries = [_]Query{
    .{ .group = "needs-you", .argv = &.{ "list", "--label", "jeeves:needs-you", "--status", "all", "--limit", "0" } },
    .{ .group = "needs-review", .argv = &.{ "list", "--label", "jeeves:needs-review", "--status", "all", "--limit", "0" } },
    .{ .group = "active", .argv = &.{ "list", "--status", "in_progress", "--limit", "0" } },
    .{ .group = "ready", .argv = &.{ "ready", "--label", "jeeves:ready", "--unassigned", "--limit", "0" } },
    .{ .group = "inbox", .argv = &.{ "list", "--label", "jeeves:inbox", "--status", "open", "--limit", "0" } },
    // Without a status, br leaves out closed issues.
    .{ .group = "inventory", .argv = &.{ "list", "--deferred", "--limit", "0" } },
    // Closed tasks grow without end, so the overview holds only the newest.
    .{ .group = "inventory", .argv = &.{ "list", "--status", "closed", "--sort", "updated_at", "--limit", "50" } },
    .{ .group = "inventory", .argv = &.{ "list", "--status", "closed", "--limit", "0" } },
};
const recent = [_]usize{ 0, 1, 2, 3, 4, 5, 6 };
const every = [_]usize{ 0, 1, 2, 3, 4, 5, 7 };
fn group(i: Instance, n: usize) ![]tasks.Issue {
    if (i.deputy.len != 0 and eql(u8, queries[n].group, "inbox")) return &.{};
    return tasks.br(i, queries[n].argv);
}
const Ledger = struct { owners: tasks.Owners, rows: []Task };
fn ledger(i: Instance, picked: []const usize) !Ledger {
    const a = i.r.a;
    // The first query alone brings the Beads database up to date with its
    // JSONL file. The group queries then only read, so they can overlap.
    const owners = try tasks.ownerMap(i, try tasks.br(i, &.{ "list", "--type", "epic", "--status", "all", "--limit", "0" }), null);
    var rows: std.array_list.Managed(Task) = .init(a);
    var ids = std.StringHashMap(usize).init(a);
    for (picked, try parallel.map(i, usize, []tasks.Issue, picked, group)) |n, issues| {
        const name = queries[n].group;
        for (issues) |issue| {
            if (issue.id.len == 0 or issue.status.len == 0) return i.r.fail("invalid: missing ledger issue ID or status", .{});
            const owner = tasks.owner(issue.id, owners);
            if (i.deputy.len != 0 and !eql(u8, i.deputy, owner)) continue;
            if (eql(u8, name, "inventory")) {
                if (ids.contains(issue.id)) continue;
            } else if (eql(u8, issue.status, "closed")) continue;
            const slot = try ids.getOrPut(issue.id);
            if (!slot.found_existing) {
                slot.value_ptr.* = rows.items.len;
                const labels = issue.labels orelse &.{};
                try rows.append(.{ .id = issue.id, .title = issue.title, .assignee = issue.assignee, .owner = owner, .coordinator = if (owner.len == 0) i.main_name else try std.fmt.allocPrint(a, "{s}-{s}", .{ i.main_name, owner }), .project = project(labels), .status = issue.status, .updated_at = issue.updated_at, .labels = labels, .groups = &.{} });
            }
            const row = &rows.items[slot.value_ptr.*];
            if (row.groups.len == 0 or !eql(u8, row.groups[row.groups.len - 1], name)) row.groups = try std.mem.concat(a, Str, &.{ row.groups, &.{name} });
        }
    }
    std.mem.sort(Task, rows.items, {}, before);
    return .{ .owners = owners, .rows = rows.items };
}
const Part = enum { ledger, every_closed, workers, manager };
const Seen = union(enum) { ledger: Ledger, workers: []runs.Listed, manager: Liveness };
fn part(i: Instance, which: Part) !Seen {
    return switch (which) {
        .ledger => .{ .ledger = try ledger(i, &recent) },
        .every_closed => .{ .ledger = try ledger(i, &every) },
        // A cockpit poll must not enqueue alerts or update launch receipts.
        .workers => .{ .workers = try runs.observeRecords(i, try runs.loadAll(i), true) },
        .manager => .{ .manager = try live(i, {}) },
    };
}
// The overview holds every task that is not closed and the 50 tasks that
// closed last. A lookup of one task by ID asks for every closed task instead.
pub fn run(i: Instance, every_closed: bool) !Overview {
    const a = i.r.a;
    // Beads, the worker panes and the manager pane do not depend on each other.
    const seen = try parallel.map(i, Part, Seen, &.{ if (every_closed) .every_closed else .ledger, .workers, .manager }, part);
    const owners = seen[0].ledger.owners;
    const rows = seen[0].ledger.rows;
    var warnings: std.array_list.Managed(Str) = .init(a);
    const workers = try workerRows(i, rows, owners, seen[1].workers, &warnings);
    var coordinators: Coordinators = .init(a);
    const status = try health(i, seen[2].manager, owners, &coordinators);
    return .{ .health = status, .coordinators = coordinators.items, .observed_at = try @import("util").rfc3339.formatTime(i.r, @intFromFloat(i.r.now())), .tasks = rows, .workers = workers, .warnings = warnings.items };
}
// The rows of one decision. A project is an exact project:NAME label, and a
// task is one whole Bead ID or its suffix after the project prefix.
pub fn only(i: Instance, all: Overview, project_name: Str, task: Str, needs_you: bool) !struct { tasks: []Task, workers: []Worker } {
    var rows: std.array_list.Managed(Task) = .init(i.r.a);
    var workers: std.array_list.Managed(Worker) = .init(i.r.a);
    for (all.tasks) |t| {
        if (project_name.len != 0 and (t.project == null or !eql(u8, t.project.?, project_name))) continue;
        if (task.len != 0 and !eql(u8, t.id, task) and !(std.mem.endsWith(u8, t.id, task) and t.id.len > task.len and t.id[t.id.len - task.len - 1] == '-' and std.mem.indexOfScalar(u8, task, '-') == null)) continue;
        if (needs_you and !eql(u8, t.groups[0], "needs-you")) continue;
        try rows.append(t);
        for (all.workers) |w| if (eql(u8, w.task_id, t.id)) try workers.append(w);
    }
    return .{ .tasks = rows.items, .workers = workers.items };
}
pub fn activeWorkers(i: Instance, active: []tasks.Issue) ![]Worker {
    var warnings: std.array_list.Managed(Str) = .init(i.r.a);
    return workerRows(i, active, null, try runs.list(i), &warnings);
}
fn workerRows(i: Instance, rows: anytype, owners: ?tasks.Owners, records: []const runs.Listed, warnings: *std.array_list.Managed(Str)) ![]Worker {
    const a = i.r.a;
    const facts = try progress.load(i);
    var workers: std.array_list.Managed(Worker) = .init(a);
    for (records) |w| {
        if (owners) |map| if (i.deputy.len != 0 and !eql(u8, tasks.owner(w.task_id, map), i.deputy)) continue;
        var active = false;
        var needs = false;
        var review = false;
        for (rows) |t| {
            if (!eql(u8, t.id, w.task_id)) continue;
            active = owners == null or eql(u8, t.status, "in_progress");
            const labels = if (@TypeOf(t) == Task) t.labels else t.labels orelse &.{};
            for (labels) |label| {
                if (eql(u8, label, "jeeves:needs-you")) needs = true;
                if (eql(u8, label, "jeeves:needs-review")) review = true;
            }
        }
        if (owners == null and !active) continue;
        const fact = progress.lookup(facts, w.task_id);
        const suspect = if (fact) |f| f.suspect else "";
        const failed = active and (eql(u8, suspect, "gone") or eql(u8, w.live, "owner-gone") or (eql(u8, w.live, "pane-gone") and !w.resumable));
        const attention: Str = if (needs) "needs_you" else if (failed) "failed" else if (suspect.len != 0) "suspect" else if (review) "needs_review" else if (w.attached) "working" else "dormant";
        if (eql(u8, w.live, "unknown") or w.host_id == null) try warnings.append(try std.fmt.allocPrint(a, "unavailable: cannot verify terminal for {s}", .{w.name}));
        try workers.append(.{ .agent_session_id = w.agent_session_id, .cwd = w.cwd, .pid = w.pid, .model = @import("agents.zig").model(w.agent), .attached = w.attached, .generation = w.generation, .resumable = w.resumable, .progress_age = if (fact) |f| f.age(i.r.now()) else @max(0, i.r.now() - w.started_at), .suspect = suspect, .attention_state = attention, .name = w.name, .task_id = w.task_id, .role = w.role, .agent = w.agent.program, .coordinator = w.coordinator, .read_only = w.read_only, .phase = w.phase, .live = w.live, .backend = w.backend, .host_id = w.host_id, .session_id = w.session_id, .window_id = w.window_id, .block_id = w.block_id });
    }
    std.mem.sort(Worker, workers.items, {}, workerBefore);
    return workers.items;
}
