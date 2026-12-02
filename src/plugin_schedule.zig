// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const Runtime = @import("runtime.zig").Runtime;
const Store = @import("plugin_store.zig").Store;
const auth = @import("plugin_authority.zig");
const tick = @import("plugin_tick.zig");
const Dir = std.Io.Dir;

pub fn poll(i: Instance, scratch: *Runtime, group: *std.Io.Group) !void {
    if (i.deputy.len != 0) return;
    for (@import("worker_intercom.zig").keys) |key| if (scratch.env.get(key)) |v| {
        if (v.len != 0) return;
    };
    const diagnostic = scratch.guardDiagnostic();
    defer diagnostic.deinit();
    var s = try Store.open(scratch, i.root, false);
    defer s.close();
    var it = s.receipts.iterate();
    while (try it.next(scratch.io)) |entry| {
        if (!std.mem.endsWith(u8, entry.name, ".json")) continue;
        schedule(i, s, entry.name[0 .. entry.name.len - 5], group) catch continue;
    }
}

fn schedule(i: Instance, s: Store, id: []const u8, group: *std.Io.Group) !void {
    const rc = (try s.get(id)) orelse return;
    if (!rc.active or rc.digest == null) return;
    const grant = (try auth.read(s, rc)) orelse return;
    if (!grant.watch_tick) return;
    var ad = try auth.directory(s, id, false);
    var transferred = false;
    defer if (!transferred) ad.close(s.r.io);
    const guard = std.Io.File{ .handle = ad.handle, .flags = .{ .nonblocking = false } };
    if (!try guard.tryLock(s.r.io, .exclusive) or !try tick.eligible(s, ad, rc)) return;
    // Only immutable watcher-lifetime data and the owned lock cross the poll boundary.
    const owned = try std.heap.smp_allocator.dupe(u8, id);
    errdefer std.heap.smp_allocator.free(owned);
    try group.concurrent(s.r.io, worker, .{ i, owned, ad });
    transferred = true;
}

fn worker(i: Instance, id: []u8, ad: Dir) void {
    defer ad.close(i.r.io);
    defer std.heap.smp_allocator.free(id);
    var arena = std.heap.ArenaAllocator.init(std.heap.smp_allocator);
    defer arena.deinit();
    var r: Runtime = .{ .a = arena.allocator(), .io = i.r.io, .env = i.r.env };
    var s = Store.open(&r, i.root, false) catch return;
    defer s.close();
    const rc = s.active(id) catch return;
    const grant = (auth.read(s, rc) catch return) orelse return;
    if (!grant.watch_tick) return;
    var out: std.Io.Writer.Allocating = .init(r.a);
    const current = @import("instance.zig").resolve(&r, i.root) catch return;
    tick.runLocked(s, current, rc, null, ad, &out.writer) catch return;
}
