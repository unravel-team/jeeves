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
    timedMain(init, name, run, null);
}

pub fn timedMain(init: std.process.Init, comptime name: []const u8, comptime run: anytype, timer: ?@import("runtime.zig").Timer) void {
    @import("signals.zig").install();
    var r: Runtime = .{ .a = init.arena.allocator(), .io = init.io, .env = init.environ_map, .command_timer = timer };
    const args = init.minimal.args.toSlice(r.a) catch std.process.exit(1);
    var buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.Writer.initStreaming(.stdout(), init.io, &buffer);
    runCancelable(run, &r, args[1..], &stdout.interface) catch |err| {
        if (stdout.err) |cause| if (cause == error.BrokenPipe) return;
        if (err == error.RemoteUsagePrinted) std.process.exit(2);
        if (err == error.DiagnosticPrinted) std.process.exit(1);
        const code: u8 = if (err == error.Usage) 2 else 1;
        const message = r.diagnostic orelse @import("errors.zig").reason(err);
        if (r.json_output orelse @import("cli.zig").wantsJson(args[1..])) {
            std.json.Stringify.value(.{ .status = if (code == 2) "usage_error" else "runtime_error", .message = message, .command_started_at = if (r.report_timing) timer.?.started_at else null, .command_finished_at = if (r.report_timing) r.now() else null, .elapsed_ms = if (r.report_timing) timer.?.elapsed(r.io) else null }, .{ .emit_null_optional_fields = false }, &stdout.interface) catch return outputFailure(&stdout);
            stdout.interface.writeByte('\n') catch return outputFailure(&stdout);
            stdout.interface.flush() catch return outputFailure(&stdout);
            std.process.exit(code);
        }
        var err_buffer: [1024]u8 = undefined;
        var stderr = std.Io.File.Writer.initStreaming(.stderr(), init.io, &err_buffer);
        if (r.prelude) |prelude| @import("usage.zig").write(&stderr.interface, r.error_color, prelude) catch {};
        stderr.interface.print("{f} {s}\n", .{ r.error_color.paint(.red, name ++ ":"), message }) catch {};
        stderr.interface.flush() catch {};
        std.process.exit(code);
    };
    stdout.interface.flush() catch return outputFailure(&stdout);
}

fn outputFailure(stdout: *std.Io.File.Writer) void {
    if (stdout.err) |cause| if (cause == error.BrokenPipe) return;
    std.process.exit(1);
}
