// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const Runtime = @import("runtime.zig").Runtime;

pub const keys = [_][]const u8{ "JEEVES_WORKER_NAME", "JEEVES_WORKER_SESSION_ID", "JEEVES_WORKER_PID" };
pub fn isKey(key: []const u8) bool {
    for (keys) |k| if (std.mem.eql(u8, k, key)) return true;
    return false;
}
pub const Owner = struct {
    pid: std.posix.pid_t,
    cwd: []const u8,

    pub fn alive(w: Owner) bool {
        return @import("start.zig").alive(w.pid);
    }
    pub fn wait(w: Owner, io: std.Io) !void {
        while (w.alive()) try std.Io.sleep(io, .fromSeconds(1), .awake);
    }
};
pub const Scope = struct { instance: Instance, owner: ?Owner = null };

// Launch evidence scopes messaging only; it never changes task or manager ownership.
pub fn resolve(i: Instance) !Scope {
    const r = i.r;
    const name = r.env.get(keys[0]) orelse "";
    const session = r.env.get(keys[1]) orelse "";
    const owner = r.env.get(keys[2]) orelse "";
    if (name.len == 0 and session.len == 0 and owner.len == 0) return .{ .instance = i };
    const pid = std.fmt.parseInt(std.posix.pid_t, owner, 10) catch 0;
    if (name.len == 0 or session.len == 0 or pid <= 1) return r.fail("worker intercom requires JEEVES_WORKER_NAME, JEEVES_WORKER_SESSION_ID and JEEVES_WORKER_PID (>1)", .{});
    const w: Owner = .{ .pid = pid, .cwd = try std.process.currentPathAlloc(r.io, r.a) };
    if (!w.alive()) return r.fail("worker session owner {d} has ended", .{pid});
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(try std.mem.concat(r.a, u8, &.{ i.root, "\x00", session }), &digest, .{});
    const key = std.fmt.bytesToHex(digest[0..8].*, .lower);
    var scoped = i;
    scoped.config.state_dir = try r.path(&.{ i.base_state, "workers", &key });
    scoped.config.identity.name = name;
    scoped.config.identity.session_id = try std.mem.concat(r.a, u8, &.{ "jeeves-worker-", &key });
    return .{ .instance = scoped, .owner = w };
}

// Race a helper against owner death. Select cancellation joins the helper before
// listener cleanup can acquire the event lock and remove the ephemeral namespace.
pub fn runUntilExit(owner: Owner, r: *Runtime, comptime function: anytype, args: anytype) !void {
    const Race = union(enum) { helper: anyerror!void, owner: anyerror!void };
    var buffer: [2]Race = undefined;
    var select = std.Io.Select(Race).init(r.io, &buffer);
    defer select.cancelDiscard();
    try select.concurrent(.owner, Owner.wait, .{ owner, r.io });
    select.async(.helper, function, args);
    switch (try select.await()) {
        .helper => |result| try result,
        .owner => |result| try result,
    }
}
