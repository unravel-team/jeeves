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

/// Jobs that can add jobs. `Jobs.add` is the only call for `work`.
pub fn Jobs(comptime Job: type) type {
    return struct {
        io: std.Io,
        jobs: std.array_list.Managed(Job),
        mutex: std.Io.Mutex = .init,
        changed: std.Io.Condition = .init,
        running: usize = 0,
        failure: ?anyerror = null,
        diagnostic: ?[]const u8 = null,

        pub fn add(queue: *@This(), job: Job) !void {
            queue.mutex.lockUncancelable(queue.io);
            defer queue.mutex.unlock(queue.io);
            try queue.jobs.append(job);
            queue.changed.signal(queue.io);
        }
    };
}

/// Runs `work` for each seed and for each job that `work` adds, on at most `width` threads.
/// The newest job runs first: the follow-up of a finished job does not wait behind the seeds.
/// `work` returns its result through its job. A job and its follow-ups can write to one
/// repository. Two jobs that run at the same time must not.
/// After a failure no new job starts, and the first failure to finish wins.
pub fn run(i: Instance, comptime Job: type, seeds: []const Job, comptime work: fn (Instance, Job, *Jobs(Job)) anyerror!void) !void {
    const Runner = struct {
        fn drain(queue: *Jobs(Job), parent: Instance) void {
            var r = parent.r.*;
            var fork = parent;
            fork.r = &r;
            const io = queue.io;
            queue.mutex.lockUncancelable(io);
            defer queue.mutex.unlock(io);
            // Wake every waiter on the way out: the queue is empty for good, or it failed.
            defer queue.changed.broadcast(io);
            while (true) {
                while (queue.jobs.items.len == 0 and queue.running > 0 and queue.failure == null) queue.changed.waitUncancelable(io, &queue.mutex);
                if (queue.failure != null) return;
                const job = queue.jobs.pop() orelse return;
                queue.running += 1;
                queue.mutex.unlock(io);
                r.diagnostic = null;
                const result = work(fork, job, queue);
                queue.mutex.lockUncancelable(io);
                queue.running -= 1;
                result catch |err| if (queue.failure == null) {
                    queue.failure = err;
                    queue.diagnostic = r.diagnostic;
                };
            }
        }
    };
    var queue: Jobs(Job) = .{ .io = i.r.io, .jobs = .init(i.r.a) };
    try queue.jobs.appendSlice(seeds);
    std.mem.reverse(Job, queue.jobs.items);
    var group: std.Io.Group = .init;
    defer group.cancel(i.r.io);
    // As in `map`: ask for threads, and drain on the caller too.
    for (1..width) |_| group.concurrent(i.r.io, Runner.drain, .{ &queue, i }) catch break;
    Runner.drain(&queue, i);
    try group.await(i.r.io);
    if (queue.failure) |err| {
        i.r.diagnostic = queue.diagnostic;
        return err;
    }
}
