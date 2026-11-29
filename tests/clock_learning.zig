// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
//! Test-only executable: jeeves-session-learning with a controllable Io wall clock.
const std = @import("std");
var seconds: i64 = 0;
var original: std.Io = undefined;
fn now(userdata: ?*anyopaque, clock: std.Io.Clock) std.Io.Timestamp {
    if (clock == .real) return .{ .nanoseconds = @as(i96, seconds) * 1000000000 };
    return original.vtable.now(userdata, clock);
}
pub fn main(init: std.process.Init) void {
    var controlled = init;
    var vtable = init.io.vtable.*;
    if (init.environ_map.get("FIXTURE_NOW")) |value| {
        seconds = std.fmt.parseInt(i64, value, 10) catch @panic("invalid fixture clock");
        original = init.io;
        vtable.now = now;
        controlled.io.vtable = &vtable;
    }
    @import("jeeves_session_learning").main(controlled);
}
