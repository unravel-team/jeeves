// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const R = @import("util").Runtime;
const Context = @import("learning_workspace.zig").Context;
const state = @import("util").files;
const learning = @import("session_learning.zig");
const activity = @import("learning_activity.zig");
const extract = @import("session_extract.zig");

fn eq(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}
const Dir = std.Io.Dir;
const Tick = struct { api: u8, id: []const u8, hook: []const u8, home: []const u8, invocation_id: []const u8, observed_at: []const u8 };
const Receipt = struct { api: u8, id: []const u8, digest: []const u8, run_key: []const u8, phase: enum { intent, launched, unknown, closed }, bead: ?[]const u8, worker_id: ?[]const u8, confirmed: bool = false };
const Frozen = struct { run_key: []const u8, since: []const u8, until: []const u8, workspace: []const u8, config_hash: []const u8 };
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
fn request(out: *std.Io.Writer, f: Frozen) !void {
    try send(out, .{ .api = 1, .status = "review_requested", .run_key = f.run_key });
}
pub fn run(r: *R, out: *std.Io.Writer) !void {
    var buf: [2048]u8 = undefined;
    var reader = std.Io.File.Reader.init(.stdin(), r.io, &buf);
    const t = try json(r, Tick, try reader.interface.allocRemaining(r.a, .limited(16384)));
    const home = try env(r, "JEEVES_HOME");
    if (t.api != 1 or !eq(t.home, home) or !eq(t.id, "session_learning") or !eq(t.hook, "watch.tick") or t.invocation_id.len != 32) return error.InvalidTick;
    for (t.invocation_id) |c| if (!std.ascii.isHex(c) or std.ascii.isUpper(c)) return error.InvalidTick;
    const now: i64 = @intCast(@divFloor(try @import("util").rfc3339.timestamp(t.observed_at), 1000000000));
    if (!eq(t.observed_at, try @import("util").rfc3339.formatTime(r, now))) return error.InvalidTickTime;
    const base = try env(r, "JEEVES_PLUGIN_STATE");
    const progress = try r.path(&.{ base, "progress.json" });
    const clock_path = try r.path(&.{ base, "activity.json" });
    errdefer Dir.cwd().deleteFile(r.io, clock_path) catch {};
    var p: Progress = if (try r.read(progress)) |b| try json(r, Progress, b) else .{};
    if (p.frozen) |f| {
        const key = @import("learning_workspace.zig").hash(try std.json.Stringify.valueAlloc(r.a, .{ f.workspace, f.since, f.until }, .{}));
        if (!eq(&key, f.run_key)) return error.InvalidFrozenWindow;
        if (try r.read(try r.path(&.{ try env(r, "JEEVES_PLUGIN_RECEIPTS"), try std.mem.concat(r.a, u8, &.{ f.run_key, ".json" }) }))) |b| {
            const receipt = try json(r, Receipt, b);
            if (receipt.api != 1 or !eq(receipt.run_key, f.run_key) or !eq(receipt.id, t.id)) return error.InvalidRunReceipt;
            switch (receipt.phase) {
                .launched, .closed => {
                    if (!receipt.confirmed and (receipt.worker_id == null or receipt.bead == null or receipt.worker_id.?.len == 0 or receipt.bead.?.len == 0)) return error.InvalidRunReceipt;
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
    const bytes = (try r.read(config)) orelse return r.fail("missing session learning configuration: {s}", .{config});
    const i: Context = .{ .r = r, .root = home };
    const c = try learning.loadConfig(i, bytes);
    const settings = @import("learning_workspace.zig").hash(try std.json.Stringify.valueAlloc(r.a, c, .{}));
    if (p.frozen) |f| if (!eq(f.config_hash, &settings)) {
        p.frozen = null;
        p.consumed = null;
        try state.atomicJSON(r, progress, p);
    };
    const a = try activity.project(i);
    var ids = std.StringHashMap(void).init(r.a);
    const exclude_sessions = try std.mem.concat(r.a, []const u8, &.{ a.coordinator_ids, a.watchdog_ids, try extract.automatedAgySessions(r, c.sources.agy) });
    for (exclude_sessions) |id| try ids.put(id, {});
    var rows = std.array_list.Managed([]const u8).init(r.a);
    try rows.append(try std.json.Stringify.valueAlloc(r.a, .{ a.beads_digest, a.inbox_digest }, .{}));
    try rows.append(try r.a.dupe(u8, &settings));
    try activity.sourceRows(i, c.sources, ids, &rows);
    const digest = try activity.digest(r.a, rows);
    var obs = Observation{ .fingerprint = digest, .checked_at = now, .quiet_since = now };
    if (try r.read(clock_path)) |b| {
        const old = try json(r, Observation, b);
        const gap = @as(f64, @floatFromInt(now - old.checked_at));
        if (gap >= 0 and gap <= @min(900, (a.watch_interval_seconds) * 1.5 + 1) and eq(old.fingerprint, digest)) obs.quiet_since = old.quiet_since;
    }
    try state.atomicJSON(r, clock_path, obs);
    for (a.open_job_labels) |label| if (eq(label, "job:session_learning") or eq(label, "job:session-learning")) return idle(out);
    if (p.frozen) |f| {
        if (now - obs.quiet_since < 7200) return idle(out);
        try learning.preflight(i, c, c.workspace);
        return request(out, f);
    }
    if (now - obs.quiet_since < 7200 or (p.consumed != null and eq(p.consumed.?, digest))) return idle(out);
    const ns = try @import("util").rfc3339.timestamp(p.processed orelse c.initial_since);
    if (@mod(ns, 1000000000) != 0) return r.fail("session_learning requires an initial_since at whole seconds", .{});
    if (ns >= @as(i128, now) * 1000000000) return idle(out);
    const since = try @import("util").rfc3339.formatTime(r, @intCast(@divExact(ns, 1000000000)));
    const until = t.observed_at;
    try learning.preflight(i, c, c.workspace);
    var excluded = [_][]const u8{c.workspace};
    const counts = try extract.inventory(r, .{ .since = since, .until = until, .pi_root = c.sources.pi, .claude_root = c.sources.claude, .claude_live = c.sources.claude_live, .agy_root = c.sources.agy, .exclude_cwd = &excluded, .exclude_sessions = exclude_sessions });
    p.consumed = digest;
    if (counts.pending_review == 0) {
        p.processed = until;
        try state.appendJSON(r, try r.path(&.{ base, "skips.jsonl" }), .{ .since = since, .until = until, .counts = counts });
        try state.atomicJSON(r, progress, p);
        return idle(out);
    }
    const key = @import("learning_workspace.zig").hash(try std.json.Stringify.valueAlloc(r.a, .{ c.workspace, since, until }, .{}));
    const root = try r.path(&.{ base, "runs", &key });
    var private = try Dir.cwd().openDir(r.io, base, .{ .follow_symlinks = false });
    defer private.close(r.io);
    for ([_][]const u8{ "runs", &key }) |component| {
        private.createDir(r.io, component, .fromMode(0o700)) catch |err| if (err != error.PathAlreadyExists) return err;
        const child = try private.openDir(r.io, component, .{ .follow_symlinks = false });
        var st: std.c.Stat = undefined;
        if (std.c.fstat(child.handle, &st) != 0 or st.uid != std.c.getuid()) return error.UnsafeRunDirectory;
        private.close(r.io);
        private = child;
        if ((try private.stat(r.io)).permissions.toMode() & 0o077 != 0) return error.UnsafeRunDirectory;
    }
    try state.atomicJSON(r, try r.path(&.{ root, "input.json" }), .{ .id = &key, .since = since, .until = until, .cwd = c.workspace, .sources = c.sources, .exclude_sessions = exclude_sessions, .out = try r.path(&.{ c.output_dir, &key }), .report_dir = try r.path(&.{ c.workspace, ".agents/plans", try std.mem.concat(r.a, u8, &.{ "session-learning-", &key }) }), .rem_skill_path = c.rem_skill_path, .rem = c.tools.rem });
    p.frozen = .{ .run_key = &key, .since = since, .until = until, .workspace = c.workspace, .config_hash = &settings };
    try state.atomicJSON(r, progress, p);
    try request(out, p.frozen.?);
}
