// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const Runtime = @import("runtime.zig").Runtime;
const state = @import("util").files;
const wire = @import("intercom_wire.zig");
const heap = std.heap.smp_allocator;
const eq = std.mem.eql;
const Peer = struct { stream: wire.Stream, req: wire.Request, token: [32]u8, queue: std.Io.Queue([]const u8) };
const Ask = struct { id: [32]u8, from: *Peer, to: *Peer, expires: i96 };
const Broker = struct {
    r: *Runtime,
    mutex: std.Io.Mutex = .init,
    peers: std.ArrayList(*Peer) = .empty,
    asks: std.ArrayList(Ask) = .empty,
    fn remove(b: *Broker, p: *Peer) void {
        b.mutex.lockUncancelable(b.r.io);
        defer b.mutex.unlock(b.r.io);
        b.detach(p);
        while (p.queue.getOneUncancelable(b.r.io)) |data| heap.free(data) else |_| {}
    }
    // Caller holds the mutex. Only the serving connection owns the peer storage.
    fn detach(b: *Broker, p: *Peer) void {
        for (b.peers.items, 0..) |item, n| if (item == p) {
            _ = b.peers.swapRemove(n);
            break;
        };
        b.expire(p);
        p.queue.close(b.r.io);
    }
    fn evict(b: *Broker, p: *Peer) void {
        b.detach(p);
        p.stream.shutdown(b.r.io, .both) catch {};
    }
    fn expire(b: *Broker, p: ?*Peer) void {
        const now = std.Io.Timestamp.now(b.r.io, .awake).nanoseconds;
        var n = b.asks.items.len;
        while (n > 0) {
            n -= 1;
            const q = b.asks.items[n];
            if (q.from == p or q.to == p or q.expires <= now) _ = b.asks.swapRemove(n);
        }
    }
    fn command(b: *Broker, r: *Runtime, req: wire.Request) ![]const u8 {
        try b.mutex.lock(r.io);
        defer b.mutex.unlock(r.io);
        var sender: ?*Peer = null;
        for (b.peers.items) |p| if (eq(u8, &p.token, req.token)) {
            sender = p;
            break;
        };
        const from = sender orelse return error.ListenerNotRegistered;
        if (req.op == .list) {
            const Row = struct { name: []const u8, id: []const u8, cwd: []const u8, kind: []const u8, pid: i32, model: []const u8 = "jeeves", status: []const u8 = "idle", self: bool };
            var rows: std.ArrayList(Row) = .empty;
            for (b.peers.items) |p| try rows.append(r.a, .{ .name = p.req.name, .id = p.req.session_id, .cwd = p.req.cwd, .kind = p.req.kind, .pid = p.req.pid, .self = p == from });
            return wire.json(r.a, .{ .v = 1, .ok = true, .sessions = rows.items });
        }
        b.expire(null);
        var recipient: ?*Peer = null;
        var ask_index: ?usize = null;
        if (req.op == .reply) {
            for (b.asks.items, 0..) |q, n| if (q.to == from and eq(u8, &q.id, req.id)) {
                recipient = q.from;
                ask_index = n;
                break;
            };
            if (recipient == null) return error.NoPendingInboundAsk;
        } else {
            for (b.peers.items) |p| if (eq(u8, p.req.name, req.to) or eq(u8, p.req.session_id, req.to)) {
                recipient = p;
                break;
            };
        }
        const to = recipient orelse return error.PeerNotConnected;
        const id = try random(r.io);
        const asking = req.op == .send and req.expectsReply;
        if (asking) {
            if (b.asks.items.len >= 4096) return error.TooManyPendingAsks;
            try b.asks.ensureUnusedCapacity(heap, 1);
        }
        const bytes = try wire.json(heap, .{ .v = 1, .at = try @import("util").rfc3339.formatTime(r, @intFromFloat(r.now())), .event = "message", .id = &id, .from = from.req.name, .from_id = from.req.session_id, .cwd = from.req.cwd, .reply_to = if (req.op == .reply) @as(?[]const u8, req.id) else null, .expects_reply = asking, .no_wake = req.noWake, .text = req.text });
        {
            errdefer heap.free(bytes);
            if (bytes.len >= wire.limit) return error.MessageTooLong;
            if (try to.queue.put(r.io, &.{bytes}, 0) == 0) {
                if (!@import("start.zig").alive(to.req.pid)) {
                    b.evict(to);
                    return error.PeerNotConnected;
                }
                return error.PeerInboxFull;
            }
        }
        if (ask_index) |n| _ = b.asks.swapRemove(n);
        if (asking) b.asks.appendAssumeCapacity(.{ .id = id, .from = from, .to = to, .expires = std.Io.Timestamp.now(r.io, .awake).nanoseconds + 600 * std.time.ns_per_s });
        return wire.json(r.a, .{ .v = 1, .ok = true, .id = &id, .delivery = "delivered" });
    }
};
fn random(io: std.Io) ![32]u8 {
    var bytes: [16]u8 = undefined;
    try io.randomSecure(&bytes);
    return std.fmt.bytesToHex(bytes, .lower);
}
fn output(io: std.Io, s: wire.Stream, p: *Peer) !void {
    while (true) {
        const bytes = try p.queue.getOne(io);
        defer heap.free(bytes);
        const Race = union(enum) { sent: anyerror!void, deadline: std.Io.Cancelable!void };
        var results: [2]Race = undefined;
        var race = std.Io.Select(Race).init(io, &results);
        defer race.cancelDiscard();
        try race.concurrent(.sent, wire.write, .{ s, io, bytes });
        try race.concurrent(.deadline, std.Io.sleep, .{ io, .fromSeconds(5), .awake });
        switch (try race.await()) {
            .sent => |result| try result,
            .deadline => |result| {
                try result;
                return error.Timeout;
            },
        }
    }
}
fn closed(reader: *std.Io.Reader) !void {
    _ = try reader.takeByte();
}
fn serve(b: *Broker, r: *Runtime, s: wire.Stream) !void {
    var buf: [4096]u8 = undefined;
    var reader = s.reader(r.io, &buf);
    const req = (try std.json.parseFromSlice(wire.Request, r.a, try wire.firstLine(&reader.interface, r.a, r.io), .{})).value;
    if (req.v != 1) return error.UnsupportedVersion;
    if (req.op != .register) return wire.write(s, r.io, try b.command(r, req));
    if (req.pid <= 1 or req.session_id.len == 0 or req.name.len == 0 or req.cwd.len == 0 or req.kind.len == 0) return error.InvalidRegistration;
    var storage: [16][]const u8 = undefined;
    var peer: Peer = .{ .stream = s, .req = req, .token = try random(r.io), .queue = .init(&storage) };
    {
        try b.mutex.lock(r.io);
        defer b.mutex.unlock(r.io);
        var n = b.peers.items.len;
        while (n > 0) {
            n -= 1;
            const p = b.peers.items[n];
            for ([_][]const u8{ p.req.name, p.req.session_id }) |key| {
                if (!eq(u8, key, req.name) and !eq(u8, key, req.session_id)) continue;
                if (@import("start.zig").alive(p.req.pid)) return error.IdentityHeld;
                b.evict(p);
                break;
            }
        }
        try b.peers.append(heap, &peer);
    }
    defer b.remove(&peer);
    try wire.write(s, r.io, try wire.json(r.a, .{ .v = 1, .ok = true, .token = &peer.token }));
    const Race = union(enum) { eof: anyerror!void, writer: anyerror!void };
    var results: [2]Race = undefined;
    var race = std.Io.Select(Race).init(r.io, &results);
    defer race.cancelDiscard();
    try race.concurrent(.writer, output, .{ r.io, s, &peer });
    try race.concurrent(.eof, closed, .{&reader.interface});
    _ = try race.await();
}
fn connection(b: *Broker, s: wire.Stream) std.Io.Cancelable!void {
    defer s.close(b.r.io);
    var arena = std.heap.ArenaAllocator.init(heap);
    defer arena.deinit();
    var r = b.r.*;
    r.a = arena.allocator();
    serve(b, &r, s) catch |err| {
        if (err == error.Canceled) return error.Canceled;
        const bytes = wire.json(r.a, .{ .v = 1, .ok = false, .@"error" = @errorName(err) }) catch return;
        wire.write(s, r.io, bytes) catch {};
    };
}
pub fn run(i: Instance) !void {
    const r = i.r;
    const addr = try wire.address(i);
    const dir = std.Io.Dir.cwd();
    const directory = try r.path(&.{ i.base_state, "intercom" });
    try state.privateDir(r, directory);
    const st_dir = try dir.statFile(r.io, directory, .{ .follow_symlinks = false });
    if (st_dir.kind != .directory or st_dir.permissions.toMode() & 0o077 != 0) return r.fail("intercom directory must be private (0700): {s}", .{directory});
    const lock = try state.lock(r, try r.path(&.{ i.base_state, "intercom/broker.lock" }), false);
    defer lock.close(r.io);
    const path = try r.path(&.{ i.base_state, "intercom/broker.sock" });
    if (dir.statFile(r.io, path, .{ .follow_symlinks = false })) |st| {
        if (st.kind != .unix_domain_socket) return r.fail("refusing to replace non-socket: {s}", .{path});
        try dir.deleteFile(r.io, path);
    } else |err| if (err != error.FileNotFound) return err;
    var server = try addr.listen(r.io, .{});
    defer server.deinit(r.io);
    defer dir.deleteFile(r.io, path) catch {};
    try dir.setFilePermissions(r.io, path, .fromMode(0o600), .{});
    const pid = try r.path(&.{ i.base_state, "intercom/broker.pid" });
    try state.atomicJSON(r, pid, std.c.getpid());
    defer dir.deleteFile(r.io, pid) catch {};
    var b: Broker = .{ .r = r };
    defer b.peers.deinit(heap);
    defer b.asks.deinit(heap);
    var clients: std.Io.Group = .init;
    defer clients.cancel(r.io);
    while (true) {
        const s = try server.accept(r.io);
        clients.concurrent(r.io, connection, .{ &b, s }) catch {
            s.close(r.io);
        };
    }
}
