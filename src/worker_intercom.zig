// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const workers = @import("workers.zig");
const watchdog = @import("watchdog.zig");

pub const keys = [_][]const u8{ "JEEVES_WORKER_NAME", "JEEVES_WORKER_SESSION_ID", "JEEVES_WORKER_PID" };
pub fn isKey(key: []const u8) bool {
    for (keys) |k| if (std.mem.eql(u8, k, key)) return true;
    return false;
}
pub const Owner = struct {
    pid: i32,
    receipt: []const u8,
    session: []const u8,
    generation: u64,
    started: []const u8,

    pub fn current(w: Owner, i: Instance) !bool {
        if (!@import("start.zig").alive(w.pid)) return false;
        var arena = std.heap.ArenaAllocator.init(std.heap.smp_allocator);
        defer arena.deinit();
        var r = i.r.*;
        r.a = arena.allocator();
        const record = try r.json(struct { generation: u64 = 0, agent_session_id: []const u8, claim: ?workers.Claim = null }, (try r.read(w.receipt)) orelse return false);
        const claim = record.claim orelse return false;
        return record.generation == w.generation and claim.pid == w.pid and std.mem.eql(u8, claim.started, w.started) and std.mem.eql(u8, record.agent_session_id, w.session);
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
    const dog = std.mem.eql(u8, name, watchdog.tab);
    const rec = if (dog) blk: {
        const run = try r.json(watchdog.Run, try r.readRequired(try i.state("watchdog.json")));
        break :blk workers.Receipt{ .agent_session_id = run.agent_session_id orelse "", .claim = run.claim };
    } else try workers.readWorker(i, name);
    const owner_claim = rec.claim orelse return r.fail("worker has no claim", .{});
    if (pid != owner_claim.pid or !std.mem.eql(u8, session, rec.agent_session_id) or !try owner_claim.alive(i))
        return r.fail("worker identity does not match the current claim", .{});
    const path = if (dog) try i.state("watchdog.json") else try workers.receiptPath(i, name);
    return .{ .instance = try workerScope(i, name, session), .owner = .{ .pid = pid, .session = session, .receipt = path, .generation = rec.generation, .started = owner_claim.started } };
}

pub fn workerScope(i: Instance, name: []const u8, session: []const u8) !Instance {
    const r = i.r;
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(try std.mem.concat(r.a, u8, &.{ i.root, "\x00", session }), &digest, .{});
    const key = std.fmt.bytesToHex(digest[0..8].*, .lower);
    var scoped = i;
    scoped.config.state_dir = try r.path(&.{ i.base_state, "workers", &key });
    scoped.config.identity.name = name;
    scoped.config.identity.session_id = try std.mem.concat(r.a, u8, &.{ "jeeves-worker-", &key });
    return scoped;
}
