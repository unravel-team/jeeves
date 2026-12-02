// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const store = @import("plugin_store.zig");
const auth = @import("plugin_authority.zig");
const m = @import("plugin_manifest.zig");
const workers = @import("workers.zig");
const state = @import("state.zig");
const Instance = @import("instance.zig").Instance;
const Dir = std.Io.Dir;
const S = store.Store;
const eq = m.eq;
pub const Request = struct { api: u8, status: enum { review_requested }, run_key: []const u8, workspace: []const u8, prompt: []const u8, input_ref: []const u8, coordinator: []const u8 };
pub const Receipt = struct { api: u8, id: []const u8, digest: []const u8, run_key: []const u8, phase: enum { intent, launched, unknown, closed }, bead: ?[]const u8, worker_id: ?[]const u8 };
fn filename(s: S, key: []const u8) ![]const u8 {
    if (!store.digest(key)) return error.InvalidRunKey;
    return std.mem.concat(s.r.a, u8, &.{ key, ".json" });
}
fn load(s: S, runs: Dir, id: []const u8, key: []const u8) !?Receipt {
    const rec = (try auth.readFile(s, runs, try filename(s, key), Receipt)) orelse return null;
    if ((rec.phase == .launched or rec.phase == .closed) and (rec.worker_id == null or rec.bead == null)) return error.InvalidRunReceipt;
    if (rec.api != 1 or !store.digest(rec.digest) or !eq(id, rec.id) or !eq(key, rec.run_key)) return error.InvalidRunReceipt;
    return rec;
}
fn workerName(s: S, rec: Receipt) ![]const u8 {
    const hash = @import("skills.zig").hash(try std.json.Stringify.valueAlloc(s.r.a, .{ s.home.?, rec.id, rec.run_key }, .{}));
    return std.mem.concat(s.r.a, u8, &.{ "review-", hash[0..40] });
}
fn persist(s: S, runs: Dir, rec: Receipt) !void {
    try auth.write(s, runs, try filename(s, rec.run_key), rec);
}
const Job = struct { state: []const u8, br: []const u8, events: []const u8, coordinator: []const u8, workspace: []const u8, notified: bool = false };
fn coordinatorEvents(i: Instance, name: []const u8) ![]const u8 {
    if (eq(name, i.main_name)) return i.state("events.jsonl");
    const prefix = try std.mem.concat(i.r.a, u8, &.{ i.main_name, "-" });
    if (!std.mem.startsWith(u8, name, prefix)) return error.UnknownReviewCoordinator;
    const deputy = name[prefix.len..];
    try @import("instance.zig").validDeputy(i.r, deputy);
    const dir = try i.r.path(&.{ i.base_state, "deputies", deputy });
    if ((try Dir.cwd().statFile(i.r.io, dir, .{ .follow_symlinks = false })).kind != .directory) return error.UnknownReviewCoordinator;
    return i.r.path(&.{ dir, "events.jsonl" });
}
fn reconcile(s: S, instance: Instance, runs: Dir, jobs: Dir, rec: *Receipt) !void {
    if (rec.phase == .closed) return;
    const key = try filename(s, rec.run_key);
    var job = (try auth.readFile(s, jobs, key, Job)) orelse {
        if (rec.phase != .unknown) {
            rec.phase = .unknown;
            try persist(s, runs, rec.*);
        }
        return;
    };
    var i = instance;
    i.base_state = job.state;
    if (rec.phase == .intent or rec.phase == .unknown) {
        const name = try workerName(s, rec.*);
        const prior = rec.phase;
        rec.phase = .unknown;
        if (rec.bead) |bead| for (try workers.loadAll(i)) |w| {
            if (eq(w.name, name) and eq(w.task_id, bead) and eq(w.coordinator, job.coordinator) and eq(w.cwd, job.workspace) and w.session_id.len != 0 and w.window_id.len > 0 and w.block_id.len > 0 and w.agent_session_id.len > 0) {
                rec.worker_id = w.name;
                rec.phase = .launched;
                break;
            }
        };
        if (prior != rec.phase) try persist(s, runs, rec.*);
    }
    if (rec.phase == .launched) {
        try notify(s, jobs, &job, rec.*);
        const issues = try i.r.json(std.json.Value, try i.command(job.br, &.{ "show", rec.bead orelse return error.InvalidRunReceipt, "--json" }));
        const issue = if (issues == .array and issues.array.items.len == 1) issues.array.items[0] else issues;
        const t = @import("transcript.zig");
        if (eq(t.string(t.field(issue, "id")), rec.bead.?) and eq(t.string(t.field(issue, "status")), "closed")) {
            rec.phase = .closed;
            try persist(s, runs, rec.*);
        }
    }
}
fn notify(s: S, jobs: Dir, job: *Job, rec: Receipt) !void {
    if (job.notified) return;
    const path = job.events;
    var seen = false;
    if (try s.r.read(path)) |bytes| {
        var iter = std.mem.tokenizeScalar(u8, bytes, '\n');
        while (iter.next()) |line| {
            const t = @import("transcript.zig");
            const event = try s.r.json(std.json.Value, line);
            if (eq(t.string(t.field(event, "event")), "plugin-review-launched") and eq(t.string(t.field(event, "id")), rec.id) and eq(t.string(t.field(event, "run_key")), rec.run_key)) {
                seen = true;
                break;
            }
        }
    }
    if (!seen) try state.appendJSON(s.r, path, .{ .event = "plugin-review-launched", .coordinator = job.coordinator, .id = rec.id, .run_key = rec.run_key, .bead = rec.bead, .worker_id = rec.worker_id });
    const file = try Dir.cwd().openFile(s.r.io, path, .{ .mode = .read_write, .follow_symlinks = false });
    defer file.close(s.r.io);
    try file.sync(s.r.io);
    job.notified = true;
    try auth.write(s, jobs, try filename(s, rec.run_key), job.*);
}
pub fn snapshot(s: S, i: Instance, runs: Dir, jobs: Dir, id: []const u8, dest: Dir) !bool {
    var blocked = false;
    var it = runs.iterate();
    while (try it.next(s.r.io)) |e| {
        if (e.kind != .file or !std.mem.endsWith(u8, e.name, ".json")) return error.InvalidRunReceipt;
        var rec = (try load(s, runs, id, e.name[0 .. e.name.len - 5])) orelse return error.InvalidRunReceipt;
        try reconcile(s, i, runs, jobs, &rec);
        blocked = blocked or rec.phase == .unknown or rec.phase == .intent;
        const name = try filename(s, rec.run_key);
        const f = try dest.createFile(s.r.io, name, .{ .exclusive = true, .permissions = .fromMode(0o400) });
        defer f.close(s.r.io);
        try f.writeStreamingAll(s.r.io, try std.json.Stringify.valueAlloc(s.r.a, rec, .{}));
    }
    return blocked;
}
pub fn approval(i: Instance, g: auth.Grant) ![64]u8 {
    const config = try i.r.path(&.{ i.root, "config/plugins", try std.mem.concat(i.r.a, u8, &.{ g.id, ".json" }) });
    const bytes = try i.r.read(config);
    const hash = @import("skills.zig").hash;
    var worker_grant = g;
    worker_grant.watch_tick = false;
    return hash(try std.json.Stringify.valueAlloc(i.r.a, .{ .grant = worker_grant, .agent = @import("agents.zig").selected(i.config.agents.worker), .tools = i.config.tools, .terminal = i.config.terminal, .state = i.base_state, .identity = i.main_name, .config = if (bytes) |b| @as(?[64]u8, hash(b)) else null }, .{}));
}
pub fn admit(s: S, i: Instance, rc: store.Receipt, v: m.V, authdir: Dir, runs: Dir, jobs: Dir, base: []const u8, req: Request, blocked: bool) !Receipt {
    const r = s.r;
    const lock = try s.lock(rc.id);
    defer lock.close(r.io);
    const active = try s.active(rc.id);
    if (!eq(active.digest orelse return error.PackageChanged, rc.digest.?)) return error.PackageChanged;
    if (try load(s, runs, rc.id, req.run_key)) |rec| return rec;
    if (blocked) return error.UnknownReviewRequiresInspection;
    const grant = (try auth.read(s, rc)) orelse return error.WorkerGrantRequired;
    const g = grant.worker_request orelse return error.WorkerGrantRequired;
    if (!eq(g.prompt, req.prompt) or !eq(g.coordinator, req.coordinator) or !eq(g.workspace, req.workspace) or !eq(try r.realPath(g.workspace), g.workspace)) return error.RequestDiffersFromGrant;
    const fresh = try @import("instance.zig").resolve(r, i.root);
    const pin = (try auth.readFile(s, authdir, "worker.json", []const u8)) orelse return error.WorkerGrantRequired;
    if (!eq(pin, &try approval(fresh, grant))) return error.WorkerSettingsChanged;
    const executable = @import("agents.zig").executable(fresh.config, fresh.config.agents.worker.program);
    if (!std.fs.path.isAbsolute(executable)) return error.MissingWorkerExecutable;
    try Dir.cwd().access(r.io, executable, .{ .execute = true });
    var job = Job{ .events = try coordinatorEvents(fresh, g.coordinator), .coordinator = g.coordinator, .workspace = g.workspace, .state = fresh.base_state, .br = fresh.config.tools.br };
    const ref = try std.fmt.allocPrint(r.a, "runs/{s}/input.json", .{req.run_key});
    if (!eq(ref, req.input_ref)) return error.InvalidInputReference;
    var dir = try Dir.cwd().openDir(r.io, base, .{ .follow_symlinks = false });
    defer dir.close(r.io);
    const file = try m.file(r, dir, ref);
    defer file.close(r.io);
    var st: std.c.Stat = undefined;
    if (std.c.fstat(file.handle, &st) != 0 or st.uid != std.c.getuid() or (try file.stat(r.io)).permissions.toMode() & 0o777 != 0o600) return error.UnsafeReviewInput;
    var tree = try s.tree(rc);
    defer tree.close(r.io);
    const asset = for (m.list(v, "prompts")) |p| {
        if (eq(m.str(p, "name"), g.prompt)) break m.str(p, "file");
    } else return error.UndeclaredPrompt;
    const endpoint = try @import("terminal_host.zig").probe(fresh, false);
    if (!std.mem.startsWith(u8, endpoint, "unix://")) return error.LocalEndpointRequired;
    const data = try std.json.Stringify.valueAlloc(r.a, .{ .run_key = req.run_key, .workspace = g.workspace, .persona = g.persona, .coordinator = g.coordinator, .entry = try r.path(&.{ rc.root, m.str(v, "entry") }), .input = try r.path(&.{ base, ref }) }, .{});
    const prompt = try std.mem.concat(r.a, u8, &.{ try m.text(r, tree, asset), "\n\nApproved review data:\n", data, "\n" });
    var rec = Receipt{ .api = 1, .id = rc.id, .digest = rc.digest.?, .run_key = req.run_key, .phase = .intent, .bead = null, .worker_id = null };
    try auth.write(s, jobs, try filename(s, rec.run_key), job);
    try persist(s, runs, rec);
    errdefer if (rec.phase == .intent) {
        rec.phase = .unknown;
        persist(s, runs, rec) catch {};
    };
    const issue = try r.json(struct { id: []const u8 }, try fresh.command(fresh.config.tools.br, &.{ "create", try std.mem.concat(r.a, u8, &.{ "Plugin review: ", rc.id }), "--type", "task", "--status", "in_progress", "--labels", try std.mem.concat(r.a, u8, &.{ "job:", rc.id }), "--description", data, "--json" }));
    if (issue.id.len == 0) return error.AmbiguousBead;
    rec.bead = issue.id;
    try persist(s, runs, rec);
    const w = try workers.launch(fresh, .{ .name = try workerName(s, rec), .task = issue.id, .cwd = g.workspace, .brief = try r.path(&.{ rc.root, asset }), .prompt = prompt, .review = .{ .persona = g.persona, .coordinator = g.coordinator } });
    rec.phase = .launched;
    rec.worker_id = w.name;
    try persist(s, runs, rec);
    try notify(s, jobs, &job, rec);
    return rec;
}
