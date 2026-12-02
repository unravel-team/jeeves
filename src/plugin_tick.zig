// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const S = @import("plugin_store.zig");
const auth = @import("plugin_authority.zig");
const m = @import("plugin_manifest.zig");
const Instance = @import("instance.zig").Instance;
const review = @import("plugin_review.zig");
const Dir = std.Io.Dir;
fn call(s: S.Store, i: Instance, argv: []const []const u8, env: *std.process.Environ.Map, input: []const u8) ![]const u8 {
    const r = s.r;
    const Race = union(enum) { result: anyerror!std.process.RunResult, timeout: std.Io.Cancelable!void };
    var buffer: [2]Race = undefined;
    var select = std.Io.Select(Race).init(r.io, &buffer);
    defer select.cancelDiscard();
    try select.concurrent(.timeout, std.Io.sleep, .{ r.io, std.Io.Duration.fromSeconds(30), .awake });
    select.async(.result, @import("child.zig").runGroup, .{ r.a, r.io, std.process.RunOptions{ .argv = argv, .cwd = .{ .path = i.root }, .environ_map = env, .stdout_limit = .limited(16384), .stderr_limit = .limited(8192) }, input });
    const result = switch (try select.await()) {
        .result => |res| try res,
        .timeout => return error.TickTimeout,
    };
    if (result.term != .exited or result.term.exited != 0) return error.HookFailed;
    return result.stdout;
}
fn emit(out: *std.Io.Writer, value: anytype) !void {
    try std.json.Stringify.value(value, .{}, out);
    try out.writeByte('\n');
}
pub fn run(s: S.Store, i: Instance, rc: S.Receipt, v: m.V, env: *std.process.Environ.Map, out: *std.Io.Writer) !void {
    const r = s.r;
    if (i.deputy.len != 0) return error.MainHomeRequired;
    var ad = try auth.directory(s, rc.id, true);
    defer ad.close(r.io);
    const guard = std.Io.File{ .handle = ad.handle, .flags = .{ .nonblocking = false } };
    if (!try guard.tryLock(r.io, .exclusive)) return r.fail("plugin check busy", .{});
    defer guard.unlock(r.io);
    var runs = try auth.private(s, ad, "runs", true);
    defer runs.close(r.io);
    var random: [16]u8 = undefined;
    try r.io.randomSecure(&random);
    const invocation = std.fmt.bytesToHex(random, .lower);
    const base = env.get("JEEVES_PLUGIN_STATE").?;
    const temp = try r.path(&.{ base, &invocation });
    try Dir.cwd().createDir(r.io, temp, .fromMode(0o700));
    defer Dir.cwd().deleteTree(r.io, temp) catch {};
    const receipts = try r.path(&.{ temp, "receipts" });
    try Dir.cwd().createDir(r.io, receipts, .fromMode(0o700));
    var snapshot = try Dir.cwd().openDir(r.io, receipts, .{ .follow_symlinks = false });
    defer snapshot.close(r.io);
    const blocked = try review.snapshot(s, i, runs, rc.id, snapshot);
    try snapshot.setPermissions(r.io, .fromMode(0o500));
    defer snapshot.setPermissions(r.io, .fromMode(0o700)) catch {};
    try env.put("JEEVES_PLUGIN_RECEIPTS", receipts);
    const activity = try r.path(&.{ temp, "activity.json" });
    try @import("state.zig").atomicJSON(r, activity, try @import("plugin_activity.zig").project(i));
    try env.put("JEEVES_PLUGIN_ACTIVITY", activity);
    const request = try std.json.Stringify.valueAlloc(r.a, .{ .api = 1, .id = rc.id, .hook = "watch.tick", .invocation_id = &invocation, .home = s.home.?, .observed_at = try @import("rfc3339.zig").formatTime(r, @intFromFloat(@floor(r.now()))) }, .{});
    const response = try call(s, i, &.{ try r.path(&.{ rc.root, m.str(v, "entry") }), "hook", "watch.tick" }, env, request);
    if (!std.unicode.utf8ValidateSlice(response)) return error.InvalidHookResponse;
    const val = try std.json.parseFromSliceLeaky(m.V, r.a, response, .{});
    if (val != .object) return error.InvalidHookResponse;
    const api = val.object.get("api") orelse return error.InvalidHookResponse;
    if (api != .integer or api.integer != 1) return error.InvalidHookResponse;
    const status = val.object.get("status") orelse return error.InvalidHookResponse;
    if (status != .string) return error.InvalidHookResponse;
    if (m.eq(status.string, "idle")) {
        if (val.object.count() != 2) return error.InvalidHookResponse;
        return emit(out, .{ .api = 1, .status = "idle" });
    }
    const req = try std.json.parseFromValueLeaky(review.Request, r.a, val, .{});
    if (!S.digest(req.run_key)) return error.InvalidRunKey;
    try emit(out, try review.admit(s, i, rc, v, ad, runs, base, req, blocked));
}
