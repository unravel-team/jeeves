// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const Scope = @import("worker_intercom.zig").Scope;
const wire = @import("intercom_wire.zig");
const state = @import("state.zig");
fn reap(io: std.Io, child_: std.process.Child) std.Io.Cancelable!void {
    var child = child_;
    _ = child.wait(io) catch |err| switch (err) {
        error.Canceled => return error.Canceled,
        else => return,
    };
}
fn connect(i: Instance, children: *std.Io.Group) !wire.Stream {
    const r = i.r;
    const addr = try wire.address(i);
    if (addr.connect(r.io)) |s| return s else |err| switch (err) {
        error.FileNotFound, error.ConnectionRefused => {},
        else => return err,
    }
    // Serialize competing auto-starters, not broker ownership. Only the
    // broker's own lifetime lock permits unlinking a stale socket.
    const starting = try state.lock(r, try r.path(&.{ i.base_state, "intercom/start.lock" }), true);
    defer starting.close(r.io);
    if (addr.connect(r.io)) |s| return s else |err| switch (err) {
        error.FileNotFound, error.ConnectionRefused => {},
        else => return err,
    }
    if (try state.tryLock(r, try r.path(&.{ i.base_state, "intercom/broker.lock" }))) |available| {
        available.close(r.io);
        const exe = try std.process.executablePathAlloc(r.io, r.a);
        var env = try @import("process.zig").cleanEnv(r);
        _ = env.swapRemove("JEEVES_HOST");
        const child = try std.process.spawn(r.io, .{ .argv = &.{ exe, "--home", i.root, "intercom", "broker" }, .environ_map = &env, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore, .pgid = 0 });
        try children.concurrent(r.io, reap, .{ r.io, child });
    }
    for (0..100) |_| {
        try std.Io.sleep(r.io, .fromMilliseconds(30), .awake);
        if (addr.connect(r.io)) |s| return s else |err| switch (err) {
            error.FileNotFound, error.ConnectionRefused => {},
            else => return err,
        }
    }
    if (try r.read(try r.path(&.{ i.base_state, "intercom/broker.pid" }))) |bytes| {
        const pid = std.fmt.parseInt(i32, std.mem.trim(u8, bytes, " \t\r\n"), 10) catch 0;
        if (@import("start.zig").alive(pid)) return r.fail("broker PID {d} is live but its socket is unavailable; inspect the process and broker lock", .{pid});
    }
    return r.fail("broker did not start; run `jeeves intercom broker` for diagnostics", .{});
}
fn emit(i: Instance, out: *std.Io.Writer, path: []const u8, value: anytype) !void {
    try state.appendJSON(i.r, path, value);
    try std.json.Stringify.value(value, .{}, out);
    try out.writeByte('\n');
    try out.flush();
}
pub fn listen(scope: Scope, out: *std.Io.Writer) !void {
    const i = scope.instance;
    const r = i.r;
    const path = try i.state("intercom/inbox.jsonl");
    const token = try i.state("intercom/session.token");
    var children: std.Io.Group = .init;
    defer children.cancel(r.io); // Never terminate the shared broker on listener exit.
    const req = try wire.json(r.a, .{ .v = 1, .op = "register", .session_id = i.config.identity.session_id, .name = i.config.identity.name, .cwd = if (scope.owner) |o| o.cwd else i.root, .kind = if (scope.owner != null) @as([]const u8, "worker") else if (i.deputy.len != 0) @as([]const u8, "deputy") else @as([]const u8, "manager"), .pid = if (scope.owner) |o| o.pid else std.c.getpid() });
    while (true) {
        var arena = std.heap.ArenaAllocator.init(std.heap.smp_allocator);
        defer arena.deinit();
        var local = r.*;
        local.a = arena.allocator();
        var scoped = i;
        scoped.r = &local;
        const s = connect(scoped, &children) catch |err| {
            r.diagnostic = if (local.diagnostic) |d| try r.a.dupe(u8, d) else null;
            return err;
        };
        defer s.close(r.io);
        try wire.write(s, r.io, req);
        var buf: [4096]u8 = undefined;
        var reader = s.reader(r.io, &buf);
        const reg = try local.json(struct { ok: bool, token: []const u8 = "", @"error": []const u8 = "" }, try wire.firstLine(&reader.interface, local.a, r.io));
        if (!reg.ok or reg.token.len == 0) return r.fail("broker refused registration: {s}", .{reg.@"error"});
        try state.atomicBytes(r, token, reg.token);
        defer std.Io.Dir.cwd().deleteFile(r.io, token) catch {};
        try emit(i, out, path, .{ .enqueued_at = r.now(), .at = try @import("session_learning.zig").formatTime(&local, @intFromFloat(r.now())), .event = "connected", .name = i.config.identity.name, .session_id = i.config.identity.session_id });
        while (true) {
            var frame = std.heap.ArenaAllocator.init(std.heap.smp_allocator);
            defer frame.deinit();
            const bytes = wire.line(&reader.interface, frame.allocator()) catch |err| switch (err) {
                error.EndOfStream => break,
                error.ReadFailed => {
                    if (reader.err) |cause| if (cause == error.Canceled) return error.Canceled;
                    break;
                },
                else => return err,
            };
            const v = try std.json.parseFromSlice(std.json.Value, frame.allocator(), bytes, .{});
            var event = v.value;
            if (event != .object) return error.InvalidBrokerFrame;
            try event.object.put(frame.allocator(), "enqueued_at", .{ .float = r.now() });
            try emit(i, out, path, event);
        }
        try emit(i, out, path, .{ .enqueued_at = r.now(), .at = try @import("session_learning.zig").formatTime(&local, @intFromFloat(r.now())), .event = "disconnected", .@"error" = "broker connection closed" });
        try std.Io.sleep(r.io, .fromMilliseconds(250), .awake);
    }
}
