// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Runtime = @import("runtime.zig").Runtime;

/// Interactive transports inherit streams and retain child ownership on cancellation.
pub fn run(r: *Runtime, argv: []const []const u8, cwd: ?[]const u8, env: *const std.process.Environ.Map) !std.process.Child.Term {
    return runStreams(r, argv, cwd, env, null, false);
}
pub fn runStreams(r: *Runtime, argv: []const []const u8, cwd: ?[]const u8, env: *const std.process.Environ.Map, input: ?std.Io.File, output_to_stderr: bool) !std.process.Child.Term {
    var child = std.process.spawn(r.io, .{ .argv = argv, .cwd = if (cwd) |p| .{ .path = p } else .inherit, .environ_map = env, .stdin = if (input) |f| .{ .file = f } else .inherit, .stdout = if (output_to_stderr) .{ .file = .stderr() } else .inherit, .stderr = .inherit }) catch |err| return r.failPath("fork/exec", argv[0], err);
    const pid = child.id.?;
    var waited = false;
    defer if (!waited) {
        const protection = r.io.swapCancelProtection(.blocked);
        defer _ = r.io.swapCancelProtection(protection);
        std.posix.kill(pid, .TERM) catch {};
        // Give the bridge time to flush and unregister before forcing shutdown.
        var reaped = false;
        var status: c_int = undefined;
        for (0..60) |_| {
            const rc = std.posix.system.waitpid(pid, &status, std.c.W.NOHANG);
            if (rc == pid or (rc < 0 and std.posix.errno(rc) == .CHILD)) {
                reaped = true;
                break;
            }
            std.Io.sleep(r.io, .fromMilliseconds(50), .awake) catch {};
        }
        if (!reaped) {
            std.posix.kill(pid, .KILL) catch {};
            while (std.posix.errno(std.posix.system.waitpid(pid, &status, 0)) == .INTR) {}
        }
        child.id = null;
    };
    const term = try child.wait(r.io);
    waited = true;
    return term;
}
