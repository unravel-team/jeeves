// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const R = @import("runtime.zig").Runtime;
const inst = @import("instance.zig");
const state = @import("state.zig");
const learning = @import("session_learning.zig");
const activity = @import("learning_activity.zig");
const project = @import("plugin_activity.zig");
const extract = @import("session_extract.zig");
const m = @import("plugin_manifest.zig");
const eq = m.eq;
const Dir = std.Io.Dir;
const Tick = struct { api: u8, id: []const u8, hook: []const u8, home: []const u8, invocation_id: []const u8, observed_at: []const u8 };
const Frozen = struct { run_key: []const u8, since: []const u8, until: []const u8, workspace: []const u8, coordinator: []const u8, config_hash: []const u8 };
const Progress = struct { processed: ?[]const u8 = null, frozen: ?Frozen = null, consumed: ?[]const u8 = null };
const Observation = struct { fingerprint: []const u8, quiet_since: i64, checked_at: i64 };
fn env(r: *R, key: []const u8) ![]const u8 {
    return r.env.get(key) orelse return error.MissingHookEnvironment;
}
fn send(out: *std.Io.Writer, v: anytype) !void {
    try std.json.Stringify.value(v, .{}, out);
    try out.writeByte('\n');
}
fn idle(out: *std.Io.Writer) !void {
    return send(out, .{ .api = 1, .status = "idle" });
}
fn json(r: *R, comptime T: type, bytes: []const u8) !T {
    return std.json.parseFromSliceLeaky(T, r.a, bytes, .{ .allocate = .alloc_always });
}
fn request(r: *R, out: *std.Io.Writer, f: Frozen) !void {
    try send(out, .{ .api = 1, .status = "review_requested", .run_key = f.run_key, .workspace = f.workspace, .coordinator = f.coordinator, .prompt = "review", .input_ref = try std.fmt.allocPrint(r.a, "runs/{s}/input.json", .{f.run_key}) });
}
pub fn run(r: *R, out: *std.Io.Writer) !void {
    var buf: [2048]u8 = undefined;
    var reader = std.Io.File.Reader.init(.stdin(), r.io, &buf);
    const t = try json(r, Tick, try reader.interface.allocRemaining(r.a, .limited(16384)));
    const home = try env(r, "JEEVES_HOME");
    if (t.api != 1 or !eq(t.home, home) or !eq(t.id, "session_learning") or !eq(t.hook, "watch.tick") or t.invocation_id.len != 32) return error.InvalidTick;
    for (t.invocation_id) |c| if (!std.ascii.isHex(c) or std.ascii.isUpper(c)) return error.InvalidTick;
    const now: i64 = @intCast(@divFloor(try @import("rfc3339.zig").timestamp(t.observed_at), 1000000000));
    if (!eq(t.observed_at, try @import("rfc3339.zig").formatTime(r, now))) return error.InvalidTickTime;
    const base = try env(r, "JEEVES_PLUGIN_STATE");
    const progress = try r.path(&.{ base, "progress.json" });
    const clock_path = try r.path(&.{ base, "activity.json" });
    errdefer Dir.cwd().deleteFile(r.io, clock_path) catch {};
    var p: Progress = if (try r.read(progress)) |b| try json(r, Progress, b) else .{};
    if (p.frozen) |f| {
        const key = @import("skills.zig").hash(try std.json.Stringify.valueAlloc(r.a, .{ f.workspace, f.since, f.until }, .{}));
        if (!eq(&key, f.run_key)) return error.InvalidFrozenWindow;
        if (try r.read(try r.path(&.{ try env(r, "JEEVES_PLUGIN_RECEIPTS"), try std.mem.concat(r.a, u8, &.{ f.run_key, ".json" }) }))) |b| {
            const receipt = try json(r, @import("plugin_review.zig").Receipt, b);
            if (receipt.api != 1 or !eq(receipt.run_key, f.run_key) or !eq(receipt.id, t.id)) return error.InvalidRunReceipt;
            switch (receipt.phase) {
                .launched, .closed => {
                    if (receipt.worker_id == null or receipt.bead == null or receipt.worker_id.?.len == 0 or receipt.bead.?.len == 0) return error.InvalidRunReceipt;
                    p.processed = f.until;
                    p.frozen = null;
                    try state.atomicJSON(r, progress, p);
                },
                .intent, .unknown => {},
            }
            return idle(out);
        }
    }
    const config = try env(r, "JEEVES_PLUGIN_CONFIG");
    const bytes = (try r.read(config)) orelse {
        Dir.cwd().deleteFile(r.io, clock_path) catch |e| if (e != error.FileNotFound) return e;
        return idle(out);
    };
    const i = try inst.resolve(r, home);
    const c = try learning.loadConfig(i, config, true);
    if (!c.enabled) {
        Dir.cwd().deleteFile(r.io, clock_path) catch |e| if (e != error.FileNotFound) return e;
        return idle(out);
    }
    const settings = @import("skills.zig").hash(bytes);
    const a = try json(r, project.Projection, try r.readRequired(try env(r, "JEEVES_PLUGIN_ACTIVITY")));
    if (a.api != 1 or !@import("plugin_store.zig").digest(a.beads_digest) or !@import("plugin_store.zig").digest(a.inbox_digest)) return error.InvalidActivity;
    var ids = std.StringHashMap(void).init(r.a);
    const exclude_sessions = try std.mem.concat(r.a, []const u8, &.{ a.coordinator_ids, a.watchdog_ids });
    for (exclude_sessions) |id| try ids.put(id, {});
    var rows = std.array_list.Managed([]const u8).init(r.a);
    try rows.append(try std.json.Stringify.valueAlloc(r.a, a, .{}));
    try rows.append(try r.a.dupe(u8, &settings));
    try activity.sourceRows(i, c.sources, ids, &rows);
    const digest = try project.digest(r.a, rows);
    var obs = Observation{ .fingerprint = digest, .checked_at = now, .quiet_since = now };
    if (try r.read(clock_path)) |b| {
        const old = try json(r, Observation, b);
        const gap = @as(f64, @floatFromInt(now - old.checked_at));
        if (gap >= 0 and gap <= @min(900, (i.config.watch.interval_seconds orelse 600) * 1.5 + 1) and eq(old.fingerprint, digest)) obs.quiet_since = old.quiet_since;
    }
    try state.atomicJSON(r, clock_path, obs);
    if ((try @import("tasks.zig").br(i, &.{ "list", "--label-any", "job:session_learning", "--label-any", "job:session-learning", "--deferred", "--limit", "0" })).len != 0) return idle(out);
    if (p.frozen) |f| {
        if (!eq(f.config_hash, &settings)) return error.FrozenConfigurationChanged;
        if (now - obs.quiet_since < 7200) return idle(out);
        try learning.preflight(i, c);
        return request(r, out, f);
    }
    if (now - obs.quiet_since < 7200 or (p.consumed != null and eq(p.consumed.?, digest))) return idle(out);
    const ns = try @import("rfc3339.zig").timestamp(p.processed orelse c.initial_since);
    if (@mod(ns, 1000000000) != 0) return r.fail("session_learning requires an initial_since at whole seconds", .{});
    if (ns >= @as(i128, now) * 1000000000) return idle(out);
    const since = try @import("rfc3339.zig").formatTime(r, @intCast(@divExact(ns, 1000000000)));
    const until = t.observed_at;
    try learning.preflight(i, c);
    var excluded = [_][]const u8{c.workspace};
    const counts = try extract.inventory(r, .{ .since = since, .until = until, .pi_root = c.sources.pi, .claude_root = c.sources.claude, .claude_live = c.sources.claude_live, .agy_root = c.sources.agy, .exclude_cwd = &excluded, .exclude_sessions = exclude_sessions });
    p.consumed = digest;
    if (counts.pending_review == 0) {
        p.processed = until;
        try state.appendJSON(r, try r.path(&.{ base, "skips.jsonl" }), .{ .since = since, .until = until, .counts = counts });
        try state.atomicJSON(r, progress, p);
        return idle(out);
    }
    const key = @import("skills.zig").hash(try std.json.Stringify.valueAlloc(r.a, .{ c.workspace, since, until }, .{}));
    const root = try r.path(&.{ base, "runs", &key });
    var private = try Dir.cwd().openDir(r.io, base, .{ .follow_symlinks = false });
    defer private.close(r.io);
    for ([_][]const u8{ "runs", &key }) |component| {
        const child = try @import("plugin_store.zig").sub(r, private, component, true);
        private.close(r.io);
        private = child;
        if ((try private.stat(r.io)).permissions.toMode() & 0o077 != 0) return error.UnsafeRunDirectory;
    }
    try state.atomicJSON(r, try r.path(&.{ root, "input.json" }), .{ .id = &key, .since = since, .until = until, .cwd = c.workspace, .sources = c.sources, .exclude_sessions = exclude_sessions, .out = try r.path(&.{ c.output_dir, &key }), .report_dir = try r.path(&.{ c.workspace, ".agents/plans", try std.mem.concat(r.a, u8, &.{ "session-learning-", &key }) }), .rem_skill_path = c.rem_skill_path, .rem = c.tools.rem });
    p.frozen = .{ .run_key = &key, .since = since, .until = until, .workspace = c.workspace, .coordinator = c.coordinator, .config_hash = &settings };
    try state.atomicJSON(r, progress, p);
    try request(r, out, p.frozen.?);
}
