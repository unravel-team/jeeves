// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Runtime = @import("runtime.zig").Runtime;

fn runCancelable(comptime run: anytype, r: *Runtime, args: []const []const u8, out: *std.Io.Writer) !void {
    const Race = union(enum) { work: anyerror!void, signal: anyerror!void };
    var buffer: [2]Race = undefined;
    var select = std.Io.Select(Race).init(r.io, &buffer);
    defer select.cancelDiscard();
    try select.concurrent(.signal, @import("signals.zig").wait, .{r.io});
    select.async(.work, run, .{ r, args, out });
    const first = try select.await();
    select.cancelDiscard();
    switch (first) {
        .work => |result| try result,
        .signal => return r.fail("context canceled", .{}),
    }
}

pub fn main(init: std.process.Init, comptime name: []const u8, comptime run: anytype) void {
    @import("signals.zig").install();
    var r: Runtime = .{ .a = init.arena.allocator(), .io = init.io, .env = init.environ_map };
    const args = init.minimal.args.toSlice(r.a) catch std.process.exit(2);
    var buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.Writer.initStreaming(.stdout(), init.io, &buffer);
    runCancelable(run, &r, args[1..], &stdout.interface) catch |err| {
        if (stdout.err) |cause| if (cause == error.BrokenPipe) return;
        var err_buffer: [1024]u8 = undefined;
        var stderr = std.Io.File.Writer.initStreaming(.stderr(), init.io, &err_buffer);
        if (r.prelude) |prelude| stderr.interface.writeAll(prelude) catch {};
        stderr.interface.print(name ++ ": {s}\n", .{r.diagnostic orelse @import("errors.zig").reason(err)}) catch {};
        stderr.interface.flush() catch {};
        std.process.exit(if (err == error.ChildExited) r.child_exit_code else r.exit_code);
    };
    stdout.interface.flush() catch {
        if (stdout.err) |cause| if (cause == error.BrokenPipe) return;
        std.process.exit(1);
    };
}
