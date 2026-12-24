// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Runtime = @import("runtime.zig").Runtime;

const antigravity_session_keys = [_][]const u8{
    "ANTIGRAVITY_AGENT",
    "ANTIGRAVITY_AGENTAPI_EXE",
    "ANTIGRAVITY_CONVERSATION_ID",
    "ANTIGRAVITY_CSRF_TOKEN",
    "ANTIGRAVITY_LS_ADDRESS",
    "ANTIGRAVITY_LS_VERSION",
    "ANTIGRAVITY_PROJECT_ID",
    "ANTIGRAVITY_SOURCE_METADATA",
    "ANTIGRAVITY_TRAJECTORY_ID",
};

pub fn inheritedKey(key: []const u8) bool {
    for (antigravity_session_keys) |ag_key| {
        if (std.mem.eql(u8, key, ag_key)) return true;
    }
    return std.mem.startsWith(u8, key, "PI_INTERCOM_") or std.mem.startsWith(u8, key, "JEEVES_PI_") or
        std.mem.eql(u8, key, "PI_SESSION_ID") or std.mem.eql(u8, key, "PI_SESSION_FILE") or
        std.mem.eql(u8, key, "PI_PARENT_SESSION_ID") or std.mem.eql(u8, key, "CLAUDECODE") or
        std.mem.eql(u8, key, "JEEVES_DEPUTY") or @import("worker_intercom.zig").isKey(key);
}
pub fn cleanEnv(r: *Runtime) !std.process.Environ.Map {
    var env = std.process.Environ.Map.init(r.a);
    for (r.env.keys(), r.env.values()) |key, value| {
        if (!inheritedKey(key)) try env.put(key, value);
    }
    return env;
}
pub fn command(r: *Runtime, cwd: []const u8, argv: []const []const u8) ![]const u8 {
    return commandFor(r, cwd, argv, 30);
}
pub fn commandFor(r: *Runtime, cwd: []const u8, argv: []const []const u8, seconds: u64) ![]const u8 {
    if (argv.len == 0 or argv[0].len == 0) return r.fail("required tool is not configured", .{});
    const result = try captureFor(r, cwd, argv, seconds, .unlimited);
    switch (result.term) {
        .exited => |code| if (code != 0) {
            return r.fail("{s}: exit status {d}: {s}; inspect before retrying", .{ argv[0], code, std.mem.trim(u8, result.stderr, " \t\r\n") });
        },
        else => return r.fail("{s}: terminated; inspect before retrying", .{argv[0]}),
    }
    return result.stdout;
}
pub fn captureFor(r: *Runtime, cwd: []const u8, argv: []const []const u8, seconds: u64, limit: std.Io.Limit) !std.process.RunResult {
    return captureUsing(r, cwd, argv, seconds, limit, true);
}
/// Protocol transports need separate streams and must reject, not truncate, oversized replies.
pub fn captureBounded(r: *Runtime, cwd: []const u8, argv: []const []const u8, seconds: u64, limit: std.Io.Limit) !std.process.RunResult {
    return captureUsing(r, cwd, argv, seconds, limit, false);
}
fn captureUsing(r: *Runtime, cwd: []const u8, argv: []const []const u8, seconds: u64, limit: std.Io.Limit, truncate: bool) !std.process.RunResult {
    var env = try cleanEnv(r);
    // Race the entire subprocess lifetime, including wait after both pipes close.
    // std.process.run's timeout alone only bounds individual pipe reads.
    const Race = union(enum) { result: anyerror!std.process.RunResult, timeout: std.Io.Cancelable!void };
    var buffer: [2]Race = undefined;
    var select = std.Io.Select(Race).init(r.io, &buffer);
    defer select.cancelDiscard();
    // Both sides of the race need their own thread. An async task can run
    // inline, and an inline child cannot lose to the timer. Without a thread,
    // refuse before the child starts.
    const options: std.process.RunOptions = .{ .argv = argv, .cwd = .{ .path = cwd }, .environ_map = &env, .stdout_limit = limit, .stderr_limit = limit };
    const unbounded = "{s}: not started: no thread is free to enforce the {d}-second deadline; retry";
    select.concurrent(.timeout, std.Io.sleep, .{ r.io, std.Io.Duration.fromSeconds(@intCast(seconds)), .awake }) catch return r.fail(unbounded, .{ argv[0], seconds });
    select.concurrent(.result, captureOutput, .{ r.a, r.io, options, truncate }) catch return r.fail(unbounded, .{ argv[0], seconds });
    const result = switch (try select.await()) {
        .result => |value| value catch |err| {
            if (err == error.FileNotFound and std.mem.indexOfScalar(u8, argv[0], '/') == null) return r.fail("{s}: exec: {s}: executable file not found in $PATH; inspect before retrying", .{ argv[0], try std.json.Stringify.valueAlloc(r.a, argv[0], .{}) });
            return r.fail("{s}: {s}; inspect before retrying", .{ argv[0], try r.pathError("fork/exec", argv[0], err) });
        },
        .timeout => return r.fail("{s}: context deadline exceeded; inspect before retrying", .{argv[0]}),
    };
    return result;
}
fn captureOutput(a: std.mem.Allocator, io: std.Io, options: std.process.RunOptions, truncate: bool) !std.process.RunResult {
    return if (!truncate or options.stdout_limit == .unlimited) @import("util").child.runCaptured(a, io, options) else @import("util").child.runProbe(a, io, options);
}
pub fn lookPath(r: *Runtime, tool: []const u8) ![]const u8 {
    if (std.mem.indexOfScalar(u8, tool, '/') != null) return tool;
    var paths = std.mem.splitScalar(u8, r.env.get("PATH") orelse "", ':');
    while (paths.next()) |dir| {
        const candidate = try r.path(&.{ dir, tool });
        std.Io.Dir.cwd().access(r.io, candidate, .{ .execute = true }) catch continue;
        return candidate;
    }
    return tool;
}
pub fn terminalEnv(r: *Runtime) ![][]const u8 {
    var keys: std.array_list.Managed([]const u8) = .init(r.a);
    try keys.appendSlice(&.{ "JEEVES_PI_GUARD", "JEEVES_PI_EXTENSION", "JEEVES_PI_BIN", "JEEVES_PI_ROLE", "JEEVES_PI_HOME", "PI_SESSION_ID", "PI_SESSION_FILE", "PI_PARENT_SESSION_ID", "CLAUDECODE", "JEEVES_DEPUTY", "JEEVES_WORKER_NAME", "JEEVES_WORKER_SESSION_ID", "JEEVES_WORKER_PID" });
    try keys.appendSlice(&antigravity_session_keys);
    for (r.env.keys()) |key| if (std.mem.startsWith(u8, key, "PI_INTERCOM_")) {
        try keys.append(key);
    };
    std.mem.sort([]const u8, keys.items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.less);
    var argv: std.array_list.Managed([]const u8) = .init(r.a);
    try argv.append("/usr/bin/env");
    for (keys.items) |key| try argv.appendSlice(&.{ "-u", key });
    return argv.items;
}

fn testRuntime(arena: *std.heap.ArenaAllocator, threaded: *std.Io.Threaded, env: *const std.process.Environ.Map) Runtime {
    return .{ .a = arena.allocator(), .io = threaded.io(), .env = env };
}
test "a hung command ends at its deadline when the async pool is full" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const env: std.process.Environ.Map = .init(arena.allocator());
    // With no async thread, an async child runs inline and the timer never wins.
    var threaded: std.Io.Threaded = .init(std.testing.allocator, .{ .async_limit = .nothing });
    defer threaded.deinit();
    var r = testRuntime(&arena, &threaded, &env);
    const timer = @import("runtime.zig").Timer.start(r.io);
    try std.testing.expectError(error.Reported, commandFor(&r, "/", &.{ "/bin/sleep", "30" }, 1));
    try std.testing.expect(timer.elapsed(r.io) < 10_000);
    try std.testing.expect(std.mem.indexOf(u8, r.diagnostic.?, "context deadline exceeded") != null);
    // A healthy command still returns its output on the same pool.
    try std.testing.expectEqualStrings("ok\n", try commandFor(&r, "/", &.{ "/bin/echo", "ok" }, 5));
}
test "a command does not start when no thread can enforce its deadline" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const env: std.process.Environ.Map = .init(arena.allocator());
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    // One thread serves the timer and leaves none for the child. Zero serves neither.
    for ([_]std.Io.Limit{ .limited(1), .nothing }) |limit| {
        var threaded: std.Io.Threaded = .init(std.testing.allocator, .{ .concurrent_limit = limit });
        defer threaded.deinit();
        var r = testRuntime(&arena, &threaded, &env);
        const cwd = try tmp.dir.realPathFileAlloc(r.io, ".", r.a);
        try std.testing.expectError(error.Reported, commandFor(&r, cwd, &.{ "/usr/bin/touch", "started" }, 5));
        try std.testing.expect(std.mem.indexOf(u8, r.diagnostic.?, "not started") != null);
        try std.testing.expectError(error.FileNotFound, tmp.dir.statFile(r.io, "started", .{}));
    }
}
