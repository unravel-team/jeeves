// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const state = @import("state.zig");

pub fn intercom(original: Instance, args: []const []const u8) !void {
    const r = original.r;
    if (args.len == 0) return r.fail("usage: jeeves intercom <listen|list|send|ask|reply>", .{});
    const scope = try @import("worker_intercom.zig").resolve(original);
    const i = scope.instance;
    try @import("detection.zig").validateIntercom(i);
    const listener = if (std.mem.eql(u8, args[0], "listen")) try state.lock(r, try i.state("intercom/listen.lock"), false) else null;
    defer if (listener) |held| held.close(r.io);
    defer if (listener != null) {
        if (scope.owner) |owner| {
            if (!owner.alive()) cleanup(i);
        }
    };
    const source = @embedFile("assets/intercom.mts");
    const path = try i.state(try std.fs.path.join(r.a, &.{ "assets", &@import("skills.zig").hash(source), "intercom.mts" }));
    {
        const held = try state.lock(r, try i.state("assets.lock"), true);
        defer held.close(r.io);
        if (try r.read(path)) |prior| {
            if (!std.mem.eql(u8, prior, source)) return r.fail("managed bridge asset was modified: {s}", .{path});
        } else try state.atomicBytes(r, path, source);
    }
    const context = try std.json.Stringify.valueAlloc(r.a, .{ .name = i.config.identity.name, .package_dir = i.config.intercom.package_dir, .root = if (scope.owner) |w| w.cwd else i.root, .session_id = i.config.identity.session_id, .state_dir = i.config.state_dir, .owner_pid = if (scope.owner) |w| @as(?std.posix.pid_t, w.pid) else null }, .{ .emit_null_optional_fields = false });
    var env = try @import("process.zig").cleanEnv(r);
    try env.put("JEEVES_BRIDGE_CONTEXT", context);
    const loader = try r.path(&.{ i.config.intercom.package_dir, "../tsx/dist/loader.mjs" });
    var url: std.Io.Writer.Allocating = .init(r.a);
    try url.writer.writeAll("file://");
    for (loader) |c| {
        if (std.ascii.isAlphanumeric(c) or std.mem.indexOfScalar(u8, "/-_.~", c) != null) try url.writer.writeByte(c) else try url.writer.print("%{X:0>2}", .{c});
    }
    const argv = try std.mem.concat(r.a, []const u8, &.{ &.{ i.config.tools.node, "--import", url.written(), path }, args });
    if (scope.owner) |owner| {
        try @import("worker_intercom.zig").runUntilExit(owner, r, bridge, .{ i, argv, &env });
    } else try bridge(i, argv, &env);
}
fn cleanup(i: Instance) void {
    const held = state.lock(i.r, i.state("events.lock") catch return, true) catch return;
    defer held.close(i.r.io);
    std.Io.Dir.cwd().deleteTree(i.r.io, i.config.state_dir) catch {};
}
fn bridge(i: Instance, argv: []const []const u8, env: *const std.process.Environ.Map) !void {
    const r = i.r;
    const term = try @import("transport.zig").run(r, argv, i.root, env);
    switch (term) {
        .exited => |code| if (code != 0) return r.fail("exit status {d}", .{code}),
        else => return r.fail("intercom process terminated", .{}),
    }
}
