// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
var interrupted: std.atomic.Value(bool) = .init(false);
fn handler(_: std.posix.SIG) callconv(.c) void {
    interrupted.store(true, .monotonic);
}
pub fn install() void {
    const action: std.posix.Sigaction = .{ .handler = .{ .handler = handler }, .mask = std.mem.zeroes(std.posix.sigset_t), .flags = 0 };
    std.posix.sigaction(.INT, &action, null);
    std.posix.sigaction(.TERM, &action, null);
}
pub fn wait(io: std.Io) !void {
    while (!interrupted.load(.monotonic)) try std.Io.sleep(io, .fromMilliseconds(10), .awake);
}
