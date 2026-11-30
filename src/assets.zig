// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const Runtime = @import("runtime.zig").Runtime;
const state = @import("state.zig");

const eql = std.mem.eql;

pub fn intercom(original: Instance, args: []const []const u8, out: *std.Io.Writer) !void {
    const r = original.r;
    if (args.len == 0) return r.fail("usage: jeeves intercom <listen|list|send|ask|reply>", .{});
    const scope = try @import("worker_intercom.zig").resolve(original);
    const i = scope.instance;
    const sub = args[0];
    if (eql(u8, sub, "list") or eql(u8, sub, "send") or eql(u8, sub, "ask") or eql(u8, sub, "reply")) {
        return nativeClient(i, sub, args[1..], out);
    }
    if (!eql(u8, sub, "listen")) return r.fail("usage: jeeves intercom <listen|list|send|ask|reply>", .{});
    if (args.len != 1) return r.fail("unexpected argument: {s}", .{args[1]});
    try @import("detection.zig").validateIntercom(i);
    const listener = try state.lock(r, try i.state("intercom/listen.lock"), false);
    defer listener.close(r.io);
    defer if (scope.owner) |owner| {
        if (!owner.alive()) cleanup(i);
    };
    const source = @embedFile("assets/intercom.mts");
    const path = try i.state(try std.fs.path.join(r.a, &.{ "assets", &@import("skills.zig").hash(source), "intercom.mts" }));
    {
        const held = try state.lock(r, try i.state("assets.lock"), true);
        defer held.close(r.io);
        if (try r.read(path)) |prior| {
            if (!eql(u8, prior, source)) return r.fail("managed bridge asset was modified: {s}", .{path});
        } else try state.atomicBytes(r, path, source);
    }
    const context = try std.json.Stringify.valueAlloc(r.a, .{
        .name = i.config.identity.name,
        .package_dir = i.config.intercom.package_dir,
        .root = if (scope.owner) |w| w.cwd else i.root,
        .session_id = i.config.identity.session_id,
        .state_dir = i.config.state_dir,
        .owner_pid = if (scope.owner) |w| @as(?std.posix.pid_t, w.pid) else null,
    }, .{ .emit_null_optional_fields = false });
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

fn readStdinText(r: *Runtime) ![]const u8 {
    var buffer: [4096]u8 = undefined;
    var reader = std.Io.File.Reader.init(.stdin(), r.io, &buffer);
    const raw = try reader.interface.allocRemaining(r.a, .unlimited);
    return std.mem.trimEnd(u8, raw, " \t\r\n");
}

fn nativeClient(i: Instance, sub: []const u8, rest: []const []const u8, out: *std.Io.Writer) !void {
    const r = i.r;
    var to: ?[]const u8 = null;
    var id: ?[]const u8 = null;
    var text_val: ?[]const u8 = null;
    var no_wake = false;
    var n: usize = 0;
    while (n < rest.len) : (n += 1) {
        const arg = rest[n];
        if (!std.mem.startsWith(u8, arg, "--")) return r.fail("unexpected argument: {s}", .{arg});
        const flag = arg[2..];
        const eq = std.mem.indexOfScalar(u8, flag, '=');
        const key = if (eq) |at| flag[0..at] else flag;
        var val: ?[]const u8 = if (eq) |at| flag[at + 1 ..] else null;
        if (eql(u8, key, "no-wake")) {
            if (!eql(u8, sub, "send") and !eql(u8, sub, "ask")) return r.fail("unexpected flag: no-wake", .{});
            no_wake = true;
            continue;
        }
        const allowed = (eql(u8, key, "to") and (eql(u8, sub, "send") or eql(u8, sub, "ask"))) or
            (eql(u8, key, "id") and eql(u8, sub, "reply")) or
            (eql(u8, key, "text") and !eql(u8, sub, "list"));
        if (!allowed) return r.fail("unexpected flag: {s}", .{key});
        if (val == null) {
            n += 1;
            if (n >= rest.len or @import("cli.zig").flagShaped(rest[n])) return r.fail("--{s} needs a value", .{key});
            val = rest[n];
        }
        if (eql(u8, key, "to")) to = val else if (eql(u8, key, "id")) id = val else text_val = val;
    }
    var payload: []const u8 = undefined;
    if (eql(u8, sub, "list")) {
        payload = "{\"op\":\"list\"}\n";
    } else if (eql(u8, sub, "reply")) {
        const msg_id = id orelse return r.fail("--id is required", .{});
        const raw_text = text_val orelse return r.fail("--text is required (use - to read stdin)", .{});
        if (raw_text.len == 0) return r.fail("--text is required (use - to read stdin)", .{});
        const body_text = if (eql(u8, raw_text, "-")) try readStdinText(r) else raw_text;
        payload = try std.fmt.allocPrint(r.a, "{s}\n", .{try std.json.Stringify.valueAlloc(r.a, .{ .op = "reply", .id = msg_id, .text = body_text }, .{})});
    } else {
        const recipient = to orelse return r.fail("--to is required", .{});
        const raw_text = text_val orelse return r.fail("--text is required (use - to read stdin)", .{});
        if (raw_text.len == 0) return r.fail("--text is required (use - to read stdin)", .{});
        const body_text = if (eql(u8, raw_text, "-")) try readStdinText(r) else raw_text;
        const Req = struct { op: []const u8 = "send", to: []const u8, text: []const u8, expectsReply: ?bool = null, noWake: ?bool = null };
        const req: Req = .{
            .to = recipient,
            .text = body_text,
            .expectsReply = if (eql(u8, sub, "ask")) true else null,
            .noWake = if (no_wake) true else null,
        };
        payload = try std.fmt.allocPrint(r.a, "{s}\n", .{try std.json.Stringify.valueAlloc(r.a, req, .{ .emit_null_optional_fields = false })});
    }
    const control = try i.state("intercom/control.sock");
    _ = std.Io.Dir.cwd().statFile(r.io, control, .{}) catch |err| switch (err) {
        error.FileNotFound => {
            r.exit_code = 1;
            return r.fail("the Jeeves intercom listener is not running; start `jeeves intercom listen` first", .{});
        },
        else => return r.failPath("stat", control, err),
    };
    const address = std.Io.net.UnixAddress.init(control) catch return r.fail("intercom socket path exceeds Unix domain socket limit: {s}", .{control});
    const stream = address.connect(r.io) catch |err| switch (err) {
        error.FileNotFound, error.ConnectionRefused => {
            r.exit_code = 1;
            return r.fail("the Jeeves intercom listener is not running; start `jeeves intercom listen` first", .{});
        },
        else => return r.failPath("connect", control, err),
    };
    defer stream.close(r.io);
    var wb: [4096]u8 = undefined;
    var writer = stream.writer(r.io, &wb);
    try writer.interface.writeAll(payload);
    try writer.interface.flush();
    // Signal EOF on our write half so the listener's half-open socket completes its request.
    _ = std.c.shutdown(stream.socket.handle, std.posix.SHUT.WR);
    var rb: [4096]u8 = undefined;
    var reader = stream.reader(r.io, &rb);
    const raw_reply = reader.interface.allocRemaining(r.a, .limited(4 * 1024 * 1024)) catch |err| return r.fail("intercom listener read failed: {s}", .{@import("errors.zig").reason(err)});
    const trimmed = std.mem.trim(u8, raw_reply, " \t\r\n");
    const parsed = r.json(std.json.Value, trimmed) catch return r.fail("invalid listener response: {s}", .{trimmed[0..@min(200, trimmed.len)]});
    try out.writeAll(trimmed);
    try out.writeByte('\n');
    try out.flush();
    const ok = parsed == .object and parsed.object.get("ok") != null and parsed.object.get("ok").? == .bool and parsed.object.get("ok").?.bool;
    if (!ok) {
        r.exit_code = 1;
        const msg = if (parsed == .object) if (parsed.object.get("error")) |e| if (e == .string) e.string else "intercom request failed" else "intercom request failed" else "intercom request failed";
        return r.fail("{s}", .{msg});
    }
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
