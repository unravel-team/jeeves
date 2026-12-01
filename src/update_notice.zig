// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
//! Best-effort daily update checks. The foreground command never waits for GitHub.
const std = @import("std");
const release = @import("release_info.zig");

pub const worker_arg = "--jeeves-release-check-worker";

// Only human-facing, local commands are eligible. New commands default to silent.
pub fn eligible(args: []const []const u8) bool {
    var rest = args;
    for (rest) |arg| {
        if (std.mem.startsWith(u8, arg, "--json") or std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) return false;
    }
    if (rest.len > 2 and std.mem.eql(u8, rest[0], "--home")) rest = rest[2..] else if (rest.len > 1 and std.mem.startsWith(u8, rest[0], "--home=")) rest = rest[1..];
    if (rest.len == 0) return false;
    for ([_][]const u8{ "tasks", "status", "projects", "unread", "doctor", "local-changes" }) |cmd| if (std.mem.eql(u8, rest[0], cmd)) return true;
    return false;
}

pub fn worker(init: std.process.Init, version: []const u8) void {
    refresh(init, version) catch {};
}

pub fn print(init: std.process.Init, version: []const u8) void {
    show(init, version) catch {};
}

fn enabled(init: std.process.Init, version: []const u8) bool {
    return release.isVersion(version) and !std.mem.eql(u8, init.environ_map.get("JEEVES_NO_UPDATE_CHECK") orelse "", "1");
}

fn cacheDirectory(init: std.process.Init) ![]const u8 {
    const home = init.environ_map.get("HOME") orelse return error.MissingHome;
    if (!std.fs.path.isAbsolute(home)) return error.MissingHome;
    return std.fs.path.join(init.arena.allocator(), &.{ home, ".cache/jeeves" });
}

fn show(init: std.process.Init, version: []const u8) !void {
    if (!enabled(init, version)) return;
    const a = init.arena.allocator();
    const io = init.io;
    const path = try std.fs.path.join(a, &.{ try cacheDirectory(init), try cacheName(init) });
    const cwd = std.Io.Dir.cwd();
    const stat = cwd.statFile(io, path, .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => return launch(init),
        else => return err,
    };
    if (stat.kind != .file or stat.nlink != 1) return;
    if (!fresh(io, stat)) return launch(init);
    const file = try cwd.openFile(io, path, .{ .follow_symlinks = false, .lock = .shared, .lock_nonblocking = true });
    defer file.close(io);
    var buffer: [129]u8 = undefined;
    const len = try file.readPositionalAll(io, &buffer, 0);
    if (len == buffer.len) return;
    const tag = buffer[0..len];
    if (release.isTag(tag) and release.order(tag, version) == .gt) {
        const line = try std.fmt.allocPrint(a, "jeeves {s} is available (installed v{s}). Run: jeeves update\n", .{ tag, version });
        try std.Io.File.stderr().writeStreamingAll(io, line);
    }
}

fn launch(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const exe = try std.process.executablePathAlloc(init.io, a);
    const env = try release.childEnvironment(a, init.environ_map);
    // All streams are disconnected. This short-lived CLI hands off the worker
    // at exit rather than waiting for its child to complete a network request.
    _ = try std.process.spawn(init.io, .{
        .argv = &.{ exe, worker_arg },
        .environ_map = &env,
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .ignore,
        .pgid = 0,
    });
}

fn refresh(init: std.process.Init, version: []const u8) !void {
    if (!enabled(init, version)) return;
    const io = init.io;
    const directory = try std.Io.Dir.cwd().createDirPathOpen(io, try cacheDirectory(init), .{});
    defer directory.close(io);
    const file = directory.createFile(io, try cacheName(init), .{
        .exclusive = true,
        .read = true,
        .permissions = .fromMode(0o600),
        .lock = .exclusive,
        .lock_nonblocking = true,
    }) catch |err| switch (err) {
        error.PathAlreadyExists => blk: {
            const stat = try directory.statFile(io, try cacheName(init), .{ .follow_symlinks = false });
            if (stat.kind != .file or stat.nlink != 1 or fresh(io, stat)) return;
            break :blk try directory.openFile(io, try cacheName(init), .{
                .mode = .read_write,
                .follow_symlinks = false,
                .lock = .exclusive,
                .lock_nonblocking = true,
            });
        },
        else => return err,
    };
    defer file.close(io);
    const stat = try file.stat(io);
    if (stat.kind != .file or stat.nlink != 1 or fresh(io, stat)) return;
    // Record the attempt before contacting GitHub, even if the lookup fails.
    try save(file, io, "-");
    const tag = try release.latest(init.arena.allocator(), io, init.environ_map, 2, false);
    try save(file, io, tag);
}

fn fresh(io: std.Io, stat: std.Io.File.Stat) bool {
    const age = std.Io.Clock.real.now(io).toSeconds() - stat.mtime.toSeconds();
    return stat.size != 0 and age >= 0 and age < std.time.s_per_day;
}

fn save(file: std.Io.File, io: std.Io, data: []const u8) !void {
    try file.writePositionalAll(io, data, 0);
    try file.setLength(io, data.len);
}

fn cacheName(init: std.process.Init) ![]const u8 {
    const repo = init.environ_map.get("JEEVES_REPO") orelse "unravel-team/jeeves";
    return std.fmt.allocPrint(init.arena.allocator(), "release-check-{x}", .{std.hash.Wyhash.hash(0, repo)});
}
