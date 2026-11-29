// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Runtime = @import("runtime.zig").Runtime;
const instance = @import("instance.zig");
const spring_clean = @import("spring_clean.zig");
const version = @import("build_options").version;

const eql = std.mem.eql;

const help =
    \\Usage: jeeves-spring-clean [--home PATH] [options]
    \\
    \\Read-only cleanup and exposure audit JSON (processes, MCP servers, skills,
    \\credentials, and caches). Never deletes files, kills processes, or rotates secrets.
    \\
    \\Options:
    \\  --help, -h                 Show this help without loading a home.
    \\  --version                  Print the local build version.
    \\  --home PATH                Select the Jeeves home.
    \\  --section NAME             Run one section: processes, mcp_servers, skills, credentials, other.
    \\  --since DURATION           Usage window (default 2160h).
    \\  --credential-budget DUR    Shared transcript scan time budget (default 10m).
    \\
;

fn run(r: *Runtime, argv: []const []const u8, out: *std.Io.Writer) !void {
    var home: ?[]const u8 = null;
    var o: spring_clean.Options = .{};
    var n: usize = 0;
    while (n < argv.len) : (n += 1) {
        const raw = argv[n];
        if (eql(u8, raw, "--")) {
            if (n + 1 != argv.len) return r.fail("unexpected arguments; use --help", .{});
            break;
        }
        if (raw.len < 2 or raw[0] != '-') return r.fail("unexpected arguments; use --help", .{});
        const flag = if (std.mem.startsWith(u8, raw, "--")) raw[2..] else raw[1..];
        const eq = std.mem.indexOfScalar(u8, flag, '=');
        const key = if (eq) |at| flag[0..at] else flag;
        var val: ?[]const u8 = if (eq) |at| flag[at + 1 ..] else null;
        if (eql(u8, key, "help") or eql(u8, key, "h")) return out.writeAll(help);
        if (eql(u8, key, "version")) return out.writeAll("jeeves-spring-clean " ++ version ++ "\n");
        if (eql(u8, key, "home") or eql(u8, key, "section") or eql(u8, key, "since") or eql(u8, key, "credential-budget")) {
            if (val == null) {
                n += 1;
                if (n >= argv.len) return r.fail("flag --{s} requires a value", .{key});
                val = argv[n];
            }
            if (eql(u8, key, "home")) {
                home = val.?;
            } else if (eql(u8, key, "section")) {
                o.section = val.?;
            } else {
                const seconds = spring_clean.duration(val.?) catch return r.fail("invalid duration for --{s}: {s}", .{ key, val.? });
                if (eql(u8, key, "since")) o.since = seconds else o.credential_budget = seconds;
            }
        } else return r.fail("unknown flag --{s}", .{key});
    }
    const i = try instance.resolve(r, home);
    try std.json.Stringify.value(try spring_clean.run(i, o), .{}, out);
    try out.writeByte('\n');
}

fn runCancelable(r: *Runtime, args: []const []const u8, out: *std.Io.Writer) !void {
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

pub fn main(init: std.process.Init) void {
    @import("signals.zig").install();
    var r: Runtime = .{ .a = init.arena.allocator(), .io = init.io, .env = init.environ_map };
    const args = init.minimal.args.toSlice(r.a) catch std.process.exit(2);
    var buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.Writer.initStreaming(.stdout(), init.io, &buffer);
    runCancelable(&r, args[1..], &stdout.interface) catch |err| {
        var err_buffer: [1024]u8 = undefined;
        var stderr = std.Io.File.Writer.initStreaming(.stderr(), init.io, &err_buffer);
        if (r.prelude) |prelude| stderr.interface.writeAll(prelude) catch {};
        stderr.interface.print("jeeves-spring-clean: {s}\n", .{r.diagnostic orelse @import("errors.zig").reason(err)}) catch {};
        stderr.interface.flush() catch {};
        std.process.exit(if (err == error.ChildExited) r.child_exit_code else r.exit_code);
    };
    stdout.interface.flush() catch std.process.exit(2);
}
