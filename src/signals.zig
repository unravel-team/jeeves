// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");

var interrupted: std.atomic.Value(bool) = .init(false);
var pipe_fds: [2]std.posix.fd_t = .{ -1, -1 };

fn handler(_: std.posix.SIG) callconv(.c) void {
    interrupted.store(true, .release);
    const write_fd = pipe_fds[1];
    if (write_fd >= 0) {
        const byte: [1]u8 = .{1};
        _ = std.c.write(write_fd, &byte, 1);
    }
}

pub fn install() void {
    if (pipe_fds[0] < 0) {
        var fds: [2]std.posix.fd_t = .{ -1, -1 };
        if (std.c.pipe(&fds) == 0) {
            // Keep signal pipe out of child processes; write end must never block in handler.
            _ = std.c.fcntl(fds[0], std.posix.F.SETFD, @as(c_int, std.posix.FD_CLOEXEC));
            _ = std.c.fcntl(fds[1], std.posix.F.SETFD, @as(c_int, std.posix.FD_CLOEXEC));
            const raw_flags = std.c.fcntl(fds[1], std.posix.F.GETFL);
            if (raw_flags >= 0) {
                var flags: std.posix.O = @bitCast(@as(u32, @intCast(raw_flags)));
                flags.NONBLOCK = true;
                _ = std.c.fcntl(fds[1], std.posix.F.SETFL, @as(u32, @bitCast(flags)));
            }
            pipe_fds = fds;
        }
    }
    const action: std.posix.Sigaction = .{
        .handler = .{ .handler = handler },
        .mask = std.mem.zeroes(std.posix.sigset_t),
        .flags = 0,
    };
    std.posix.sigaction(.INT, &action, null);
    std.posix.sigaction(.TERM, &action, null);
}

pub fn wait(io: std.Io) !void {
    if (interrupted.load(.acquire)) return;
    const read_fd = pipe_fds[0];
    if (read_fd >= 0) {
        const file: std.Io.File = .{ .handle = read_fd, .flags = .{ .nonblocking = false } };
        var byte: [1]u8 = undefined;
        while (!interrupted.load(.acquire)) {
            const n = file.readStreaming(io, &.{&byte}) catch |err| switch (err) {
                error.Canceled => return error.Canceled,
                else => {
                    if (interrupted.load(.acquire)) return;
                    continue;
                },
            };
            if (n > 0 or interrupted.load(.acquire)) return;
        }
        return;
    }
    while (!interrupted.load(.acquire)) try std.Io.sleep(io, .fromMilliseconds(50), .awake);
}
