// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const state = @import("state.zig");

pub fn run(original: Instance, out: *std.Io.Writer, follow: bool, poll: f64) !void {
    const scope = try @import("worker_intercom.zig").resolve(original);
    if (scope.owner) |owner| {
        try @import("worker_intercom.zig").runUntilExit(owner, original.r, drain, .{ scope.instance, out, follow, poll, true });
    } else try drain(scope.instance, out, follow, poll, false);
}
fn drain(i: Instance, out: *std.Io.Writer, follow: bool, poll: f64, worker: bool) !void {
    const r = i.r;
    const held = try state.lock(r, try i.state("events.lock"), false);
    defer held.close(r.io);
    var cursor: std.json.ObjectMap = .{};
    const checkpoint = try i.state("events-cursor.json");
    if (try r.read(checkpoint)) |bytes| {
        const saved = try r.json(std.json.Value, bytes);
        if (saved != .object) return r.fail("invalid event cursor", .{});
        cursor = saved.object;
        for (cursor.values()) |*offset| {
            if (offset.* == .null) offset.* = .{ .integer = 0 };
            if (offset.* != .integer) return r.fail("invalid event cursor", .{});
        }
    }
    const paths = [_][]const u8{ try i.state("events.jsonl"), try i.state("intercom/inbox.jsonl") };
    while (true) {
        for (if (worker) paths[1..] else paths[0..]) |path| {
            const f = std.Io.Dir.cwd().openFile(r.io, path, .{}) catch |err| switch (err) {
                error.FileNotFound => continue,
                else => return err,
            };
            defer f.close(r.io);
            const previous = cursor.get(path) orelse std.json.Value{ .integer = 0 };
            if (previous != .integer or previous.integer < 0) return r.fail("invalid negative cursor", .{});
            var offset: u64 = @intCast(previous.integer);
            if (offset > (try f.stat(r.io)).size) offset = 0;
            var buffer: [16384]u8 = undefined;
            var line: std.array_list.Managed(u8) = .init(std.heap.page_allocator);
            defer line.deinit();
            var read_at = offset;
            while (true) {
                const n = try f.readPositional(r.io, &.{&buffer}, read_at);
                if (n == 0) break;
                read_at += n;
                var begin: usize = 0;
                for (buffer[0..n], 0..) |c, at| if (c == '\n') {
                    try line.appendSlice(buffer[begin .. at + 1]);
                    try out.writeAll(line.items);
                    try out.flush();
                    offset += line.items.len;
                    try cursor.put(r.a, path, .{ .integer = @intCast(offset) });
                    try state.atomicMap(r, checkpoint, std.json.Value{ .object = cursor });
                    line.clearRetainingCapacity();
                    begin = at + 1;
                };
                try line.appendSlice(buffer[begin..n]);
            }
        }
        if (!follow) return;
        try std.Io.sleep(r.io, .fromNanoseconds(@intFromFloat(poll * 1e9)), .awake);
    }
}
