// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");

/// Collect both pipes concurrently, and retain PID ownership through a canceled
/// wait. Zig 0.17 child.wait clears its handle even when wait returns Canceled.
/// Killing the saved, still-unreaped child prevents an orphan in that case.
pub fn runCaptured(a: std.mem.Allocator, io: std.Io, options: std.process.RunOptions) !std.process.RunResult {
    return runCapturedInput(a, io, options, null);
}
fn writeInput(io: std.Io, file: std.Io.File, input: []const u8) void {
    defer file.close(io);
    file.writeStreamingAll(io, input) catch {};
}
pub fn runCapturedInput(a: std.mem.Allocator, io: std.Io, options: std.process.RunOptions, input: ?[]const u8) !std.process.RunResult {
    return capture(a, io, options, input, null, false);
}
pub fn runGroup(a: std.mem.Allocator, io: std.Io, options: std.process.RunOptions, input: []const u8) !std.process.RunResult {
    return capture(a, io, options, input, null, true);
}
/// Version probes retain a bounded combined prefix and drain the remaining bytes.
pub fn runProbe(a: std.mem.Allocator, io: std.Io, options: std.process.RunOptions) !std.process.RunResult {
    return capture(a, io, options, null, options.stdout_limit.toInt(), false);
}
fn capture(a: std.mem.Allocator, io: std.Io, options: std.process.RunOptions, input: ?[]const u8, truncate: ?usize, group: bool) !std.process.RunResult {
    var child = try std.process.spawn(io, .{ .pgid = if (group) 0 else null, .argv = options.argv, .cwd = options.cwd, .environ_map = options.environ_map, .stdin = if (input != null) .pipe else .ignore, .stdout = .pipe, .stderr = .pipe });
    const pid = child.id.?;
    var waited = false;
    defer if (!waited) {
        std.posix.kill(if (group) -pid else pid, .KILL) catch {};
        if (child.id != null) child.kill(io) else {
            // The canceled wait already closed the pipes, but did not reap.
            var status: c_int = undefined;
            while (true) {
                const rc = std.posix.system.waitpid(pid, &status, 0);
                switch (std.posix.errno(rc)) {
                    .INTR => continue,
                    else => break,
                }
            }
        }
    };
    var input_future: ?std.Io.Future(void) = null;
    if (input) |bytes| {
        const file = child.stdin.?;
        input_future = io.concurrent(writeInput, .{ io, file, bytes }) catch |err| {
            file.close(io);
            child.stdin = null;
            return err;
        };
        child.stdin = null;
    }
    defer if (input_future) |*future| future.cancel(io);
    var buffers: std.Io.File.MultiReader.Buffer(2) = undefined;
    var reader: std.Io.File.MultiReader = undefined;
    reader.init(a, io, buffers.toStreams(), &.{ child.stdout.?, child.stderr.? });
    defer reader.deinit();
    var prefix: std.Io.Writer.Allocating = .init(a);
    defer prefix.deinit();
    while (reader.fill(4096, .none)) |_| {
        if (truncate) |limit| {
            for (0..2) |n| {
                const stream = reader.reader(n);
                const bytes = stream.buffered();
                try prefix.writer.writeAll(bytes[0..@min(bytes.len, limit - prefix.written().len)]);
                stream.tossBuffered();
            }
            continue;
        }
        if (options.stdout_limit.toInt()) |limit| if (reader.reader(0).bufferedLen() > limit) return error.StreamTooLong;
        if (options.stderr_limit.toInt()) |limit| if (reader.reader(1).bufferedLen() > limit) return error.StreamTooLong;
    } else |err| switch (err) {
        error.EndOfStream => {},
        else => return err,
    }
    try reader.checkAnyError();
    if (input_future) |*future| future.await(io);
    const term = try child.wait(io);
    waited = true;
    if (truncate != null) return .{ .term = term, .stdout = try a.dupe(u8, prefix.written()), .stderr = "" };
    const stdout = try reader.toOwnedSlice(0);
    errdefer a.free(stdout);
    return .{ .term = term, .stdout = stdout, .stderr = try reader.toOwnedSlice(1) };
}
