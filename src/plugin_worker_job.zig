// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const store = @import("plugin_store.zig");
const auth = @import("plugin_runtime.zig");
const m = @import("plugin_manifest.zig");
const workers = @import("workers.zig");
const state = @import("state.zig");
const Instance = @import("instance.zig").Instance;
const Dir = std.Io.Dir;
const S = store.Store;
const eq = m.eq;
pub const Request = struct { api: u8, status: enum { review_requested }, run_key: []const u8 };
pub const Receipt = struct { api: u8, id: []const u8, digest: []const u8, run_key: []const u8, phase: enum { intent, launched, unknown, closed }, bead: ?[]const u8, worker_id: ?[]const u8, confirmed: bool = false };
fn filename(s: S, key: []const u8) ![]const u8 {
    if (!store.digest(key)) return error.InvalidRunKey;
    return std.mem.concat(s.r.a, u8, &.{ key, ".json" });
}
pub fn load(s: S, runs: Dir, id: []const u8, key: []const u8) !?Receipt {
    const rec = (try auth.readFile(s, runs, try filename(s, key), Receipt)) orelse return null;
    if ((rec.phase == .launched or (rec.phase == .closed and !rec.confirmed)) and (rec.worker_id == null or rec.bead == null)) return error.InvalidRunReceipt;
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
pub fn resolve(s: S, i: Instance, id: []const u8, key: []const u8, launched: bool) !Receipt {
    var ad = try auth.directory(s, id, false);
    defer ad.close(s.r.io);
    const guard = std.Io.File{ .handle = ad.handle, .flags = .{ .nonblocking = false } };
    if (!try guard.tryLock(s.r.io, .exclusive)) return s.r.fail("plugin check busy", .{});
    var runs = try auth.private(s, ad, "runs", false);
    defer runs.close(s.r.io);
    var rec = (try load(s, runs, id, key)) orelse return s.r.fail("no receipt for this run key", .{});
    if (rec.phase != .unknown) return s.r.fail("only unknown receipts can be resolved", .{});
    try @import("plugins.zig").confirm(s.r, .{ .operation = "resolve", .home = i.root, .receipt = rec, .resolution = if (launched) "launched" else "abandoned" });
    if (launched) {
        rec.confirmed = true;
        rec.worker_id = try workerName(s, rec);
        rec.phase = if (rec.bead != null) .launched else .closed;
        try persist(s, runs, rec);
    } else {
        try runs.deleteFile(s.r.io, try filename(s, key));
        try auth.sync(s, runs);
    }
    return rec;
}
pub fn readConfig(r: *@import("runtime.zig").Runtime, path: []const u8) !?[]const u8 {
    const dir = Dir.cwd();
    const stat = dir.statFile(r.io, path, .{}) catch |e| if (e == error.FileNotFound) return null else return e;
    if (stat.kind != .file) return error.InvalidPluginConfig;
    return try dir.readFileAlloc(r.io, path, r.a, .limited(m.limit));
}
pub fn admit(s: S, i: Instance, rc: store.Receipt, v: m.V, runs: Dir, jobs: Dir, base: []const u8, req: Request, config_path: []const u8, initial_config: ?[]const u8, scheduled: bool, blocked: bool) !Receipt {
    const r = s.r;
    const lock = try s.lock(rc.id);
    defer lock.close(r.io);
    try auth.checkSelection(s, rc, scheduled);
    if (try load(s, runs, rc.id, req.run_key)) |rec| return rec;
    if (blocked) return error.UnknownReviewRequiresInspection;
    const fresh = try @import("instance.zig").resolve(r, i.root);
    const config = (try readConfig(r, config_path)) orelse return r.fail("workspace and persona required in {s}", .{config_path});
    if (initial_config == null or !eq(initial_config.?, config)) return error.PluginConfigChanged;
    const g = try r.json(struct { workspace: []const u8 = "", persona: []const u8 = "" }, config);
    if (g.workspace.len == 0) return r.fail("workspace is required in {s}", .{config_path});
    if (!m.name(g.persona, false)) return r.fail("invalid persona in {s}", .{config_path});
    const workspace = try r.realPath(try @import("instance.zig").resolvePath(r, i.root, g.workspace));
    if (auth.overlaps(workspace, s.root) or auth.overlaps(workspace, try auth.path(s))) return error.ReviewWorkspaceOverlapsPluginStorage;
    if ((try Dir.cwd().statFile(r.io, workspace, .{})).kind != .directory) return error.NotDir;
    var dirs = std.array_list.Managed([]const u8).init(r.a);
    try dirs.appendSlice(&.{ rc.root, workspace, base });
    if (eq(fresh.config.agents.worker.program, "agy")) {
        // Only the operator's reviewed configuration may extend sandbox access.
        // The untrusted hook reply and frozen input cannot grant directories.
        const declared = try r.json(struct {
            output_dir: []const u8 = "",
            sources: struct { pi: []const u8 = "", claude: []const u8 = "", claude_live: []const u8 = "", agy: []const u8 = "" } = .{},
        }, config);
        for ([_][]const u8{ declared.output_dir, declared.sources.pi, declared.sources.claude, declared.sources.claude_live, declared.sources.agy }) |value| {
            if (value.len == 0) continue;
            const path = try @import("instance.zig").canonicalFuture(r, try @import("instance.zig").resolvePath(r, i.root, value));
            if (eq(path, "/") or eq(path, r.env.get("HOME") orelse "") or auth.overlaps(path, s.root) or auth.overlaps(path, try auth.path(s))) return error.UnsafeReviewDirectory;
            try dirs.append(path);
        }
    }
    const executable = @import("agents.zig").executable(fresh.config, fresh.config.agents.worker.program);
    if (!std.fs.path.isAbsolute(executable)) return error.MissingWorkerExecutable;
    try Dir.cwd().access(r.io, executable, .{ .execute = true });
    var job = Job{ .events = try fresh.state("events.jsonl"), .coordinator = fresh.config.identity.name, .workspace = workspace, .state = fresh.base_state, .br = fresh.config.tools.br };
    const ref = try std.fmt.allocPrint(r.a, "runs/{s}/input.json", .{req.run_key});
    var dir = try Dir.cwd().openDir(r.io, base, .{ .follow_symlinks = false });
    defer dir.close(r.io);
    const file = try m.file(r, dir, ref);
    defer file.close(r.io);
    var st: std.c.Stat = undefined;
    if (std.c.fstat(file.handle, &st) != 0 or st.uid != std.c.getuid() or (try file.stat(r.io)).permissions.toMode() & 0o777 != 0o600) return error.UnsafeReviewInput;
    var tree = try s.tree(rc);
    defer tree.close(r.io);
    const asset = for (m.list(v, "prompts")) |p| {
        if (eq(m.str(p, "name"), "review")) break m.str(p, "file");
    } else return error.UndeclaredPrompt;
    const endpoint = try @import("terminal_host.zig").probe(fresh, false);
    if (!std.mem.startsWith(u8, endpoint, "unix://")) return error.LocalEndpointRequired;
    const data = try std.json.Stringify.valueAlloc(r.a, .{ .run_key = req.run_key, .workspace = workspace, .persona = g.persona, .coordinator = fresh.config.identity.name, .entry = try r.path(&.{ rc.root, m.str(v, "entry") }), .input = try r.path(&.{ base, ref }) }, .{});
    const prompt = try std.mem.concat(r.a, u8, &.{ try m.text(r, tree, asset), "\n\nApproved review data:\n", data, "\n" });
    var rec = Receipt{ .api = 1, .id = rc.id, .digest = rc.digest.?, .run_key = req.run_key, .phase = .intent, .bead = null, .worker_id = null };
    try auth.write(s, jobs, try filename(s, rec.run_key), job);
    try persist(s, runs, rec);
    var rejected = false;
    errdefer if (!rejected and rec.phase == .intent) {
        rec.phase = .unknown;
        persist(s, runs, rec) catch {};
    };
    const result = try @import("process.zig").captureBounded(r, fresh.root, &.{ fresh.config.tools.br, "create", try std.mem.concat(r.a, u8, &.{ "Plugin review: ", rc.id }), "--type", "task", "--status", "in_progress", "--assignee", fresh.config.identity.actor, "--labels", try std.mem.concat(r.a, u8, &.{ "job:", rc.id }), "--description", data, "--json" }, 30, .limited(65536));
    const issue = r.json(struct { id: []const u8 }, result.stdout) catch null;
    if (result.term == .exited and result.term.exited != 0 and (issue == null or issue.?.id.len == 0)) {
        try runs.deleteFile(r.io, try filename(s, rec.run_key));
        try auth.sync(s, runs);
        rejected = true;
        return error.BeadCreateFailed;
    }
    if (issue == null or result.term != .exited) return error.AmbiguousBead;
    if (issue.?.id.len == 0) return error.AmbiguousBead;
    rec.bead = issue.?.id;
    try persist(s, runs, rec);
    if (!result.term.success()) return error.AmbiguousBead;
    const w = try workers.launch(fresh, .{ .name = try workerName(s, rec), .task = issue.?.id, .cwd = workspace, .brief = try r.path(&.{ rc.root, asset }), .prompt = prompt, .review = .{ .persona = g.persona, .coordinator = fresh.config.identity.name, .dirs = dirs.items } });
    rec.phase = .launched;
    rec.worker_id = w.name;
    try persist(s, runs, rec);
    try notify(s, jobs, &job, rec);
    return rec;
}
