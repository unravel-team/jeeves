// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
//! Bounded parallel reads. A board waits for the slowest unit, not for the sum.
const std = @import("std");
const Instance = @import("instance.zig").Instance;

/// Enough to hide tool start-up time. Low enough to spare jj, br and Rex.
const width = 8;

/// Calls `work` once for each input and returns the outputs in input order.
/// Each task has its own Runtime copy, so that diagnostics never cross tasks.
/// The first failure in input order wins, with its own diagnostic, as in a loop.
/// `work` must only read shared state. Units must not write to the same repository.
pub fn map(i: Instance, comptime In: type, comptime Out: type, inputs: []const In, comptime work: fn (Instance, In) anyerror!Out) ![]Out {
    const Slot = struct { out: anyerror!Out, diagnostic: ?[]const u8 = null };
    const Queue = struct {
        next: std.atomic.Value(usize) = .init(0),
        fn drain(queue: *@This(), parent: Instance, in: []const In, slots: []Slot) void {
            var r = parent.r.*;
            var fork = parent;
            fork.r = &r;
            while (true) {
                const n = queue.next.fetchAdd(1, .monotonic);
                if (n >= in.len) return;
                r.diagnostic = null;
                slots[n].out = work(fork, in[n]);
                slots[n].diagnostic = r.diagnostic;
            }
        }
    };
    const slots = try i.r.a.alloc(Slot, inputs.len);
    for (slots) |*slot| slot.* = .{ .out = error.Canceled };
    var queue: Queue = .{};
    var group: std.Io.Group = .init;
    defer group.cancel(i.r.io);
    // Ask for threads, not async tasks: the async pool has one thread per CPU
    // and counts the deadline timers too, so it would make the width depend on
    // the machine. The caller drains too. With no thread to spare, it does the
    // whole queue as a plain loop.
    for (1..@max(1, @min(width, inputs.len))) |_| group.concurrent(i.r.io, Queue.drain, .{ &queue, i, inputs, slots }) catch break;
    queue.drain(i, inputs, slots);
    try group.await(i.r.io);
    const outputs = try i.r.a.alloc(Out, inputs.len);
    for (slots, outputs) |slot, *output| output.* = slot.out catch |err| {
        i.r.diagnostic = slot.diagnostic;
        return err;
    };
    return outputs;
}
