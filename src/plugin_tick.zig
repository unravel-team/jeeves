// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const S = @import("plugin_store.zig");
const auth = @import("plugin_runtime.zig");
const m = @import("plugin_manifest.zig");
const Instance = @import("instance.zig").Instance;
const review = @import("plugin_worker_job.zig");
const Dir = std.Io.Dir;
pub const Last = struct { observed_at: []const u8, status: enum { failed, idle, review_requested }, failures: u32, reason: ?[]const u8 = null, run_key: ?[]const u8 = null };
const History = struct { digest: []const u8, last: Last, next_eligible_at: i64 };
pub fn last(s: S.Store, rc: S.Receipt) !?Last {
    if (!s.explicit or rc.digest == null) return null;
    var ad = auth.directory(s, rc.id, false) catch |e| if (e == error.FileNotFound) return null else return e;
    defer ad.close(s.r.io);
    const h = (try auth.readFile(s, ad, "tick.json", History)) orelse return null;
    return if (m.eq(h.digest, rc.digest.?)) h.last else null;
}
fn call(s: S.Store, i: Instance, argv: []const []const u8, env: *std.process.Environ.Map, input: []const u8) ![]const u8 {
    const r = s.r;
    const Race = union(enum) { result: anyerror!std.process.RunResult, timeout: std.Io.Cancelable!void };
    var buffer: [2]Race = undefined;
    var select = std.Io.Select(Race).init(r.io, &buffer);
    defer select.cancelDiscard();
    const seconds = std.fmt.parseInt(u8, r.env.get("JEEVES_TEST_TICK_SECONDS") orelse "30", 10) catch 30;
    try select.concurrent(.timeout, std.Io.sleep, .{ r.io, std.Io.Duration.fromSeconds(std.math.clamp(seconds, 1, 30)), .awake });
    try select.concurrent(.result, @import("util").child.runGroup, .{ r.a, r.io, std.process.RunOptions{ .argv = argv, .cwd = .{ .path = i.root }, .environ_map = env, .stdout_limit = .limited(16384), .stderr_limit = .limited(8192) }, input });
    const result = switch (try select.await()) {
        .result => |res| try res,
        .timeout => return error.TickTimeout,
    };
    if (result.term != .exited or result.term.exited != 0) return if (result.stderr.len != 0) r.fail("hook failed: {s}", .{std.mem.trim(u8, result.stderr, " \r\n")}) else error.HookFailed;
    return result.stdout;
}
fn emit(out: *std.Io.Writer, value: anytype) !void {
    try std.json.Stringify.value(value, .{}, out);
    try out.writeByte('\n');
}
pub fn run(s: S.Store, i: Instance, rc: S.Receipt, v: m.V, out: *std.Io.Writer) !void {
    const r = s.r;
    if (i.deputy.len != 0) return error.MainHomeRequired;
    var ad = try auth.directory(s, rc.id, true);
    defer ad.close(r.io);
    const guard = std.Io.File{ .handle = ad.handle, .flags = .{ .nonblocking = false } };
    if (!try guard.tryLock(r.io, .exclusive)) return r.fail("plugin check busy", .{});
    defer guard.unlock(r.io);
    return runLocked(s, i, rc, v, ad, out);
}

pub fn eligible(s: S.Store, ad: Dir, rc: S.Receipt) !bool {
    const h = (try auth.readFile(s, ad, "tick.json", History)) orelse return true;
    return !m.eq(h.digest, rc.digest.?) or h.last.failures == 0 or s.r.now() >= @as(f64, @floatFromInt(h.next_eligible_at));
}

fn retryDelay(failures: u32) i64 {
    return @min(@as(i64, 30) << @intCast(@min(failures - 1, 7)), 3600);
}

test "retry delay doubles and stays capped even at a saturated failure count" {
    for ([_]u32{ 1, 2, 7, 8, std.math.maxInt(u32) }, [_]i64{ 30, 60, 1920, 3600, 3600 }) |failures, seconds| {
        try std.testing.expectEqual(seconds, retryDelay(failures));
    }
}

pub fn runLocked(s: S.Store, i: Instance, rc: S.Receipt, known_manifest: ?m.V, ad: Dir, out: *std.Io.Writer) !void {
    const r = s.r;
    const now: i64 = @intFromFloat(@floor(r.now()));
    const time = try @import("util").rfc3339.formatTime(r, now);
    const previous = try last(s, rc);
    const failures = if (previous) |p| p.failures +| 1 else 1;
    var h = History{ .digest = rc.digest.?, .last = .{ .observed_at = time, .status = .failed, .failures = failures }, .next_eligible_at = now };
    return attempt(s, i, rc, known_manifest, ad, out, time, &h) catch |err| {
        h.last.status = .failed;
        h.last.failures = failures;
        h.last.reason = switch (err) {
            error.HookFailed => "hook exited unsuccessfully",
            error.TickTimeout => "hook timed out",
            error.BeadCreateFailed => "br create failed without a Bead ID",
            else => @errorName(err),
        };
        h.next_eligible_at = @as(i64, @intFromFloat(@ceil(r.now()))) + retryDelay(failures);
        if (known_manifest == null and failures == 1) {
            const events = try i.state("events.jsonl");
            try @import("util").files.appendJSON(r, events, .{ .event = "plugin-tick-failed", .id = rc.id, .run_key = h.last.run_key, .reason = h.last.reason });
        }
        try auth.write(s, ad, "tick.json", h);
        return err;
    };
}
fn attempt(s: S.Store, i: Instance, rc: S.Receipt, known_manifest: ?m.V, ad: Dir, out: *std.Io.Writer, time: []const u8, h: *History) !void {
    const r = s.r;
    var dir = try s.tree(rc);
    defer dir.close(r.io);
    const plugins = @import("plugins.zig");
    const v = known_manifest orelse try plugins.manifest(r, dir, rc);
    if (m.list(v, "hooks").len == 0) return error.UndeclaredTick;
    var env = try plugins.environment(s, i, rc, dir, v);
    var runs = try auth.private(s, ad, "runs", true);
    defer runs.close(r.io);
    var jobs = try auth.private(s, ad, "jobs", true);
    defer jobs.close(r.io);
    var random: [16]u8 = undefined;
    try r.io.randomSecure(&random);
    const invocation = std.fmt.bytesToHex(random, .lower);
    const base = env.get("JEEVES_PLUGIN_STATE").?;
    const temp = try r.path(&.{ base, try std.mem.concat(r.a, u8, &.{ ".jeeves-tick-", &invocation }) });
    try Dir.cwd().createDir(r.io, temp, .fromMode(0o700));
    defer Dir.cwd().deleteTree(r.io, temp) catch {};
    var lease = try Dir.cwd().openDir(r.io, temp, .{ .follow_symlinks = false });
    defer lease.close(r.io);
    try S.directoryFile(lease).lock(r.io, .exclusive);
    const receipts = try r.path(&.{ temp, "receipts" });
    try Dir.cwd().createDir(r.io, receipts, .fromMode(0o700));
    var snapshot = try Dir.cwd().openDir(r.io, receipts, .{ .follow_symlinks = false });
    defer snapshot.close(r.io);
    const blocked = try review.snapshot(s, i, runs, jobs, rc.id, snapshot);
    try snapshot.setPermissions(r.io, .fromMode(0o500));
    defer snapshot.setPermissions(r.io, .fromMode(0o700)) catch {};
    try env.put("JEEVES_PLUGIN_RECEIPTS", receipts);
    const config_path = env.get("JEEVES_PLUGIN_CONFIG").?;
    const config = if (m.list(m.list(v, "hooks")[0], "effects").len > 0) try review.readConfig(r, config_path) else null;
    {
        const lock = try s.lock(rc.id);
        defer lock.close(r.io);
        try auth.checkSelection(s, rc, known_manifest == null);
    }
    const request = try std.json.Stringify.valueAlloc(r.a, .{ .api = 1, .id = rc.id, .hook = "watch.tick", .invocation_id = &invocation, .home = s.home.?, .observed_at = time }, .{});
    const response = try call(s, i, &.{ try r.path(&.{ rc.root, m.str(v, "entry") }), "hook", "watch.tick" }, &env, request);
    if (!std.unicode.utf8ValidateSlice(response)) return error.InvalidHookResponse;
    const val = try std.json.parseFromSliceLeaky(m.V, r.a, response, .{});
    if (val != .object) return error.InvalidHookResponse;
    const api = val.object.get("api") orelse return error.InvalidHookResponse;
    if (api != .integer or api.integer != 1) return error.InvalidHookResponse;
    const status = val.object.get("status") orelse return error.InvalidHookResponse;
    if (status != .string) return error.InvalidHookResponse;
    if (m.eq(status.string, "idle")) {
        if (val.object.count() != 2) return error.InvalidHookResponse;
        h.last.status = .idle;
        h.last.failures = 0;
        try auth.write(s, ad, "tick.json", h.*);
        return emit(out, .{ .api = 1, .status = "idle" });
    }
    const hooks = m.list(v, "hooks");
    if (hooks.len != 1 or m.list(hooks[0], "effects").len != 1) return error.UndeclaredWorkerRequest;
    const req = try std.json.parseFromValueLeaky(review.Request, r.a, val, .{});
    if (!S.digest(req.run_key)) return error.InvalidRunKey;
    h.last.run_key = req.run_key;
    const rec = try review.admit(s, i, rc, v, runs, jobs, base, req, config_path, config, known_manifest == null, blocked);
    h.last.status = .review_requested;
    h.last.failures = 0;
    try auth.write(s, ad, "tick.json", h.*);
    try emit(out, rec);
}
