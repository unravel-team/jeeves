// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const Runtime = @import("runtime.zig").Runtime;
const state = @import("state.zig");
const vcs = @import("vcs.zig");
const host = @import("terminal_host.zig");
const maps = @import("workspaces.zig");
const extract = @import("session_extract.zig");
const V = std.json.Value;
pub const Config = struct {
    enabled: bool = false,
    workspace: []const u8 = "",
    session_label: []const u8 = "",
    coordinator: []const u8 = "",
    persona: []const u8 = "",
    sources: @import("learning_activity.zig").Sources = .{},
    initial_since: []const u8 = "",
    output_dir: []const u8 = "",
    rem_skill_path: []const u8 = "",
    local_policy: []const u8 = "",
    global_policy: []const u8 = "",
    global_policy_sha256: []const u8 = "",
    tools: struct { rem: []const u8 = "" } = .{},
};
pub fn formatTime(r: *Runtime, seconds: i64) ![]const u8 {
    // RFC3339 UTC dates can precede the Unix epoch (configured extraction windows).
    var year: i64 = 1970;
    var days = @divFloor(seconds, 86400);
    while (days < 0) {
        year -= 1;
        days += std.time.epoch.getDaysInYear(@intCast(year));
    }
    while (days >= std.time.epoch.getDaysInYear(@intCast(year))) {
        days -= std.time.epoch.getDaysInYear(@intCast(year));
        year += 1;
    }
    var month: u4 = 1;
    while (days >= std.time.epoch.getDaysInMonth(@intCast(year), @fromBackingInt(month))) {
        days -= std.time.epoch.getDaysInMonth(@intCast(year), @fromBackingInt(month));
        month += 1;
    }
    const time = @mod(seconds, 86400);
    return std.fmt.allocPrint(r.a, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}Z", .{ @as(u64, @intCast(year)), month, @as(u64, @intCast(days + 1)), @as(u64, @intCast(@divFloor(time, 3600))), @as(u64, @intCast(@divFloor(@mod(time, 3600), 60))), @as(u64, @intCast(@mod(time, 60))) });
}
fn config(i: Instance) !Config {
    const path = try i.r.path(&.{ i.root, "config/session-learning.json" });
    var c = i.r.json(Config, try i.r.readRequired(path)) catch |err| return i.r.fail("decode {s}: {s}", .{ path, i.r.diagnostic orelse @import("errors.zig").reason(err) });
    if (!c.enabled) return c;
    inline for (.{ "workspace", "output_dir", "rem_skill_path", "local_policy", "global_policy" }) |name| {
        if (@field(c, name).len == 0) return i.r.fail("session-learning.{s} is required", .{name});
        @field(c, name) = try @import("instance.zig").resolvePath(i.r, i.root, @field(c, name));
    }
    inline for (.{ "pi", "claude", "claude_live", "agy" }) |name| if (@field(c.sources, name).len > 0) {
        @field(c.sources, name) = try @import("instance.zig").resolvePath(i.r, i.root, @field(c.sources, name));
    };
    if (c.session_label.len == 0 or c.coordinator.len == 0 or c.persona.len == 0 or c.tools.rem.len == 0 or c.global_policy_sha256.len == 0 or (c.sources.pi.len == 0 and c.sources.claude.len == 0 and c.sources.agy.len == 0)) return i.r.fail("session-learning requires session_label, coordinator, persona, tools.rem, policy hash and source roots", .{});
    if (std.mem.indexOfScalar(u8, c.tools.rem, '/') != null) c.tools.rem = try @import("instance.zig").resolvePath(i.r, i.root, c.tools.rem);
    _ = @import("tasks.zig").timestamp(c.initial_since) catch return i.r.fail("session-learning.initial_since must be RFC3339", .{});
    c.workspace = try @import("instance.zig").canonicalFuture(i.r, c.workspace);
    c.output_dir = try @import("instance.zig").canonicalFuture(i.r, c.output_dir);
    if (vcs.contained(i.root, c.output_dir)) return i.r.fail("session-learning.output_dir must be outside the coordination instance", .{});
    return c;
}
fn preflight(i: Instance, c: Config) !void {
    for ([_][]const u8{ "workspace policy", "rem skill" }, [_][]const u8{ c.local_policy, c.rem_skill_path }) |name, path| {
        const st = std.Io.Dir.cwd().statFile(i.r.io, path, .{}) catch return i.r.fail("{s} missing or not regular", .{name});
        if (st.kind != .file) return i.r.fail("{s} missing or not regular", .{name});
    }
    const policy = (i.r.read(c.global_policy) catch null) orelse return i.r.fail("global policy unavailable", .{});
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(policy, &hash, .{});
    const hex = std.fmt.bytesToHex(hash, .lower);
    if (!std.mem.eql(u8, &hex, c.global_policy_sha256)) return i.r.fail("global policy changed; operator must review the workspace policy and recorded hash", .{});
    if (try vcs.useJJ(i, c.workspace)) {
        _ = try i.command(i.config.tools.jj, &.{ "--repository", c.workspace, "status" });
        const safe = try i.command(i.config.tools.jj, &.{ "--repository", c.workspace, "log", "--no-graph", "-r", "@ & empty() ~ merges()", "-T", "commit_id" });
        const conflicts = try i.command(i.config.tools.jj, &.{ "--repository", c.workspace, "log", "--no-graph", "-r", "conflicts() & ancestors(@)", "-T", "commit_id" });
        if (std.mem.trim(u8, safe, " \r\n\t").len == 0 or std.mem.trim(u8, conflicts, " \r\n\t").len > 0) return i.r.fail("workspace working change must be fresh/empty and conflict-free", .{});
    } else {
        if (std.mem.trim(u8, try vcs.gitRead(i, c.workspace, &.{ "status", "--porcelain=v1", "--untracked-files=all" }), " \t\r\n").len > 0) return i.r.fail("workspace working tree must be clean and conflict-free", .{});
        _ = try vcs.gitRead(i, c.workspace, &.{ "rev-parse", "--verify", "HEAD" });
        for ([_][]const u8{ "MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "rebase-merge", "rebase-apply", "sequencer" }) |marker| {
            const path = std.mem.trim(u8, try vcs.gitRead(i, c.workspace, &.{ "rev-parse", "--git-path", marker }), " \r\n\t");
            if (vcs.exists(i, try @import("instance.zig").resolvePath(i.r, c.workspace, path))) return i.r.fail("workspace has an unfinished Git operation: {s}", .{marker});
        }
    }
    if (i.config.tools.br.len == 0 or @import("agents.zig").executable(i.config, i.config.agents.worker.program).len == 0) return i.r.fail("tools.br and worker executable are required", .{});
}
fn note(i: Instance, run_: V, message: []const u8) !void {
    const bead = extract.string(extract.field(run_, "bead"));
    _ = try i.command(i.config.tools.br, &.{ "comments", "add", bead, try std.mem.concat(i.r.a, u8, &.{ message, "\n", try std.json.Stringify.valueAlloc(i.r.a, run_, .{}) }), "--json" });
    _ = try i.command(i.config.tools.br, &.{ "sync", "--flush-only" });
}
fn event(i: Instance, phase: []const u8, until: []const u8, reason: []const u8, run_: ?V) !void {
    var key = try maps.value(i, .{ .phase = phase, .until = if (std.mem.eql(u8, phase, "failed")) "" else until, .reason = reason });
    if (std.mem.eql(u8, phase, "failed")) if (run_) |r| {
        try maps.put(i, &key, "run", extract.string(extract.field(r, "id")));
    };
    const path = try i.state("session-learning/event-key.json");
    if (try i.r.read(path)) |bytes| {
        const previous = try i.r.json(V, bytes);
        if (previous == .object and previous.object.count() == key.object.count()) {
            var equal = true;
            var it = key.object.iterator();
            while (it.next()) |entry| if (!std.mem.eql(u8, extract.string(previous.object.get(entry.key_ptr.*) orelse .null), extract.string(entry.value_ptr.*))) {
                equal = false;
            };
            if (equal) return;
        }
    }
    var e = try maps.value(i, .{ .event = "session-learning", .phase = phase, .until = until });
    if (reason.len > 0) try maps.put(i, &e, "reason", reason);
    if (run_) |r| {
        try maps.put(i, &e, "run", extract.string(extract.field(r, "id")));
        try maps.put(i, &e, "bead", extract.string(extract.field(r, "bead")));
    }
    try state.appendJSON(i.r, try i.state("events.jsonl"), e);
    try state.atomicJSON(i.r, path, key);
}
fn session(i: Instance, c: Config) ![]const u8 {
    const terminal = try host.read(i);
    const endpoint = try host.probe(i, false);
    if (!std.mem.startsWith(u8, endpoint, "unix://")) return i.r.fail("session-learning requires a local terminal server", .{});
    const listing = try terminal.groups();
    var sid: []const u8 = "";
    for (listing) |s| if (std.mem.eql(u8, s.label, c.session_label)) {
        if (sid.len > 0) return i.r.fail("ambiguous session-learning terminal groups; inspect before retrying", .{});
        sid = s.session_id;
    };
    if (sid.len > 0) return sid;
    const created = try (try host.mutation(i)).createGroup(c.session_label, c.workspace);
    if (created.len == 0) return i.r.fail("ambiguous terminal group creation", .{});
    return created;
}
const Job = struct { i: Instance, until: []const u8 = "", run_: ?V = null };
fn check(job: *Job, c: Config) !V {
    const i = job.i;
    const r = i.r;
    const activity = try @import("learning_activity.zig").observe(i, c.sources);
    const pending = try @import("tasks.zig").br(i, &.{ "list", "--label", "job:session-learning", "--deferred", "--limit", "0" });
    if (pending.len > 0) {
        var ids: std.array_list.Managed([]const u8) = .init(r.a);
        for (pending) |p| try ids.append(p.id);
        return maps.value(i, .{ .phase = "busy", .beads = ids.items });
    }
    const cursor_path = try i.state("session-learning/processed.json");
    const Cursor = struct { until: []const u8 };
    const cursor: Cursor = if (try r.read(cursor_path)) |bytes| try r.json(Cursor, bytes) else .{ .until = c.initial_since };
    const since = @import("tasks.zig").timestamp(cursor.until) catch return r.fail("invalid learning cursor", .{});
    const now: i64 = @intFromFloat(@floor(r.now()));
    if (!activity.due or since >= @as(i128, now) * 1000000000) return maps.value(i, .{ .phase = "not-idle", .since = cursor.until, .quiet_since = activity.quiet_since });
    job.until = try formatTime(r, now);
    try preflight(i, c);
    var excluded = [_][]const u8{c.workspace};
    const counts = try extract.inventory(r, .{ .since = cursor.until, .until = job.until, .pi_root = c.sources.pi, .claude_root = c.sources.claude, .claude_live = c.sources.claude_live, .agy_root = c.sources.agy, .exclude_cwd = &excluded });
    if (counts.pending_review == 0) {
        const reason = try std.fmt.allocPrint(r.a, "nothing reviewable: files={d}, pending_review={d}, skipped={d}", .{ counts.files, counts.pending_review, counts.skipped });
        const skipped = try maps.value(i, .{ .phase = "skipped", .since = cursor.until, .until = job.until, .reason = reason, .counts = counts });
        try state.atomicJSON(r, cursor_path, skipped);
        try @import("learning_activity.zig").consume(i);
        // The event stream wakes the manager. Empty windows belong only in
        // learning state/logs, so this path cannot trigger a model turn.
        try state.appendJSON(r, try i.state("session-learning/skips.jsonl"), skipped);
        return skipped;
    }
    var random: [16]u8 = undefined;
    try r.io.randomSecure(&random);
    const hex = std.fmt.bytesToHex(random, .lower);
    const id = try r.a.dupe(u8, &hex);
    const out = try r.path(&.{ c.output_dir, id });
    const exe = try @import("template.zig").shellQuote(r, try std.process.executablePathAlloc(r.io, r.a));
    var run_ = try maps.value(i, .{ .id = id, .since = cursor.until, .until = job.until, .cwd = c.workspace, .report_dir = try r.path(&.{ c.workspace, ".agents/plans", try std.mem.concat(r.a, u8, &.{ "session-learning-", id }) }), .coordinator = c.coordinator, .persona = c.persona, .sources = c.sources, .out = out, .extractor = try std.mem.concat(r.a, u8, &.{ exe, " extract" }), .rem_skill_path = c.rem_skill_path, .rem = c.tools.rem, .agent = @import("agents.zig").selected(i.config.agents.worker), .agent_session_id = try i.config.agents.worker.sessionID(r, id), .agent_name = try std.mem.concat(r.a, u8, &.{ "session-learning:", id }) });
    const bytes = try i.command(i.config.tools.br, &.{ "create", try std.mem.concat(r.a, u8, &.{ "session-learning ", job.until[0..10] }), "--type", "task", "--status", "in_progress", "--labels", "job:session-learning", "--description", try std.json.Stringify.valueAlloc(r.a, run_, .{}), "--json" });
    const issue = try r.json(struct { id: []const u8 = "" }, bytes);
    if (issue.id.len == 0) return r.fail("ambiguous learning Bead creation; inspect ledger before retrying", .{});
    try maps.put(i, &run_, "bead", issue.id);
    job.run_ = run_;
    try note(i, run_, "Launch intent before terminal creation:");
    const sid = try session(i, c);
    try maps.put(i, &run_, "session_id", sid);
    try maps.put(i, &run_, "terminal", (try host.selection(i)).terminal);
    job.run_ = run_;
    try note(i, run_, "Launch intent before tab creation:");
    try state.privateDir(r, out);
    const prompt = try std.mem.concat(r.a, u8, &.{ @embedFile("assets/session-learning.md"), "\n## This run\n\n```json\n", try std.json.Stringify.valueAlloc(r.a, run_, .{ .whitespace = .indent_2 }), "\n```\n" });
    const agents = @import("agents.zig");
    const rules_dir = if (std.mem.eql(u8, i.config.agents.worker.program, "agy"))
        try agents.writeRules(r, try r.path(&.{ out, "agy-rules" }), try agents.agyWorkerInstructions(i))
    else
        "";
    const payload = try std.mem.concat(r.a, []const u8, &.{ try @import("process.zig").terminalEnv(r), &.{try std.mem.concat(r.a, u8, &.{ "REM_PERSONA=", c.persona })}, try agents.workerArgvWithRules(i, i.config.agents.worker, extract.string(extract.field(run_, "agent_name")), extract.string(extract.field(run_, "agent_session_id")), prompt, rules_dir) });
    const created = try (try host.mutation(i)).launch(.{ .group = sid, .label = extract.string(extract.field(run_, "agent_name")), .cwd = c.workspace, .argv = payload });
    if (created.window_id.len == 0 or created.block_ids.len != 1 or created.block_ids[0].len == 0) return r.fail("ambiguous learning launch; inspect open Bead and terminal before retrying", .{});
    try state.atomicJSON(r, cursor_path, .{ .until = job.until });
    try @import("learning_activity.zig").consume(i);
    try maps.put(i, &run_, "window_id", created.window_id);
    try maps.put(i, &run_, "block_id", created.block_ids[0]);
    job.run_ = run_;
    try note(i, run_, "Terminal dispatch confirmed; dispatch is not completion:");
    const snapshot = try (try host.read(i)).foreground(sid, created.block_ids[0]);
    try maps.put(i, &run_, "process", snapshot.raw);
    job.run_ = run_;
    try note(i, run_, "Process snapshot is not task completion:");
    try event(i, "launched", job.until, "", run_);
    try maps.put(i, &run_, "phase", "launched");
    return run_;
}
/// The watcher ignores an absent optional job; explicit checks still diagnose it.
pub fn poll(i: Instance) !void {
    if (i.deputy.len > 0) return;
    if (!vcs.exists(i, try i.r.path(&.{ i.root, "config/session-learning.json" }))) return;
    _ = try run(i);
}
pub fn run(i: Instance) !V {
    if (i.deputy.len > 0) return i.r.fail("Only the main manager may perform this command", .{});
    const held = try state.lock(i.r, try i.state("session-learning/job.lock"), false);
    defer held.close(i.r.io);
    const c = try config(i);
    if (!c.enabled) return maps.value(i, .{ .phase = "disabled" });
    var job: Job = .{ .i = i };
    return check(&job, c) catch |err| {
        const reason = i.r.diagnostic orelse @import("errors.zig").reason(err);
        if (job.run_) |run_| note(i, run_, try std.mem.concat(i.r.a, u8, &.{ "Launch failed; inspect before closing this Bead: ", reason })) catch {};
        event(i, "failed", job.until, reason, job.run_) catch {};
        i.r.diagnostic = reason;
        return err;
    };
}
