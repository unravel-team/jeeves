// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const Runtime = @import("runtime.zig").Runtime;
const state = @import("util").files;

const eql = std.mem.eql;
const wire = @import("intercom_wire.zig");

pub fn intercom(original: Instance, args: []const []const u8, out: *std.Io.Writer) !void {
    const r = original.r;
    if (args.len == 0) return r.usage("usage: jeeves intercom <listen|list|send|ask|reply|broker>", .{});
    const scope = try @import("worker_intercom.zig").resolve(original);
    const i = scope.instance;
    const sub = args[0];
    if (eql(u8, sub, "list") or eql(u8, sub, "send") or eql(u8, sub, "ask") or eql(u8, sub, "reply")) {
        return nativeClient(i, sub, args[1..], out);
    }
    if (eql(u8, sub, "broker") and args.len == 1) return @import("intercom_broker.zig").run(i);
    if (!eql(u8, sub, "listen")) return r.usage("usage: jeeves intercom <listen|list|send|ask|reply|broker>", .{});
    if (args.len != 1) return r.usage("unexpected argument: {s}", .{args[1]});
    try @import("detection.zig").validateIntercom(i);
    const listener = try state.lock(r, try i.state("intercom/listen.lock"), false);
    defer listener.close(r.io);
    defer if (scope.owner) |owner| {
        if (!owner.alive()) cleanup(i);
    };
    if (scope.owner != null) {
        // Watchdogs and workers launched before claims still need a listener.
        const guard = r.guardDiagnostic();
        defer guard.deinit();
        @import("workers.zig").attach(original, .{}) catch {};
    }
    const listen = @import("intercom_listener.zig").listen;
    if (scope.owner) |owner| try @import("worker_intercom.zig").runUntilExit(owner, r, listen, .{ scope, out }) else try listen(scope, out);
}

fn readStdinText(r: *Runtime) ![]const u8 {
    var buffer: [4096]u8 = undefined;
    var reader = std.Io.File.Reader.init(.stdin(), r.io, &buffer);
    const raw = try reader.interface.allocRemaining(r.a, .limited(wire.limit));
    return std.mem.trimEnd(u8, raw, " \t\r\n");
}

fn nativeClient(i: Instance, sub: []const u8, rest: []const []const u8, out: *std.Io.Writer) !void {
    const r = i.r;
    const command = r.command_timer.?;
    r.report_timing = true;
    var to: ?[]const u8 = null;
    var id: ?[]const u8 = null;
    var text_val: ?[]const u8 = null;
    var no_wake = false;
    var n: usize = 0;
    while (n < rest.len) : (n += 1) {
        const arg = rest[n];
        if (!std.mem.startsWith(u8, arg, "--")) return r.usage("unexpected argument: {s}", .{arg});
        const flag = arg[2..];
        const eq = std.mem.indexOfScalar(u8, flag, '=');
        const key = if (eq) |at| flag[0..at] else flag;
        var val: ?[]const u8 = if (eq) |at| flag[at + 1 ..] else null;
        if (eql(u8, key, "json")) {
            _ = try @import("cli.zig").parseBool(r, .intercom, key, val);
            continue;
        }
        if (eql(u8, key, "no-wake")) {
            if (!eql(u8, sub, "send") and !eql(u8, sub, "ask")) return r.usage("unexpected flag: no-wake", .{});
            no_wake = true;
            continue;
        }
        const allowed = (eql(u8, key, "to") and (eql(u8, sub, "send") or eql(u8, sub, "ask"))) or
            (eql(u8, key, "id") and eql(u8, sub, "reply")) or
            (eql(u8, key, "text") and !eql(u8, sub, "list"));
        if (!allowed) return r.usage("unexpected flag: {s}", .{key});
        if (val == null) {
            n += 1;
            if (n >= rest.len or @import("cli.zig").flagShaped(rest[n])) return r.usage("--{s} needs a value", .{key});
            val = rest[n];
        }
        if (eql(u8, key, "to")) to = val else if (eql(u8, key, "id")) id = val else text_val = val;
    }
    var req: wire.Request = .{ .v = 1, .op = .list };
    if (!eql(u8, sub, "list")) {
        if (eql(u8, sub, "reply")) {
            req.op = .reply;
            req.id = id orelse return r.usage("--id is required", .{});
        } else {
            req.op = .send;
            req.to = to orelse return r.usage("--to is required", .{});
            req.expectsReply = eql(u8, sub, "ask");
            req.noWake = no_wake;
        }
        const raw = text_val orelse "";
        if (raw.len == 0) return r.usage("--text is required (use - to read stdin)", .{});
        req.text = if (eql(u8, raw, "-")) try readStdinText(r) else raw;
    }
    req.token = (try r.read(try i.state("intercom/session.token"))) orelse return r.fail("the Jeeves intercom listener is not running; start `jeeves intercom listen` first", .{});
    const addr = try wire.address(i);
    const dispatch = @import("runtime.zig").Timer.start(r.io);
    const stream = addr.connect(r.io) catch return r.fail("the Jeeves intercom listener is not running; start `jeeves intercom listen` first", .{});
    defer stream.close(r.io);
    try wire.write(stream, r.io, try wire.json(r.a, req));
    var rb: [4096]u8 = undefined;
    var reader = stream.reader(r.io, &rb);
    const trimmed = try wire.firstLine(&reader.interface, r.a, r.io);
    const dispatch_ms = dispatch.elapsed(r.io);
    const dispatch_end = r.now();
    var parsed = r.json(std.json.Value, trimmed) catch return r.fail("invalid listener response: {s}", .{trimmed[0..@min(200, trimmed.len)]});
    if (!(parsed == .object and parsed.object.contains("error") and @import("cli.zig").wantsJson(rest))) {
        if (parsed == .object) {
            try parsed.object.put(r.a, "command_started_at", .{ .float = command.started_at });
            try parsed.object.put(r.a, "dispatch_started_at", .{ .float = dispatch.started_at });
            try parsed.object.put(r.a, "dispatch_finished_at", .{ .float = dispatch_end });
            try parsed.object.put(r.a, "dispatch_elapsed_ms", .{ .integer = dispatch_ms });
            try parsed.object.put(r.a, "command_finished_at", .{ .float = r.now() });
            try parsed.object.put(r.a, "elapsed_ms", .{ .integer = command.elapsed(r.io) });
            try std.json.Stringify.value(parsed, .{}, out);
        } else try out.writeAll(trimmed);
        try out.writeByte('\n');
        try out.flush();
    }
    const ok = parsed == .object and parsed.object.get("ok") != null and parsed.object.get("ok").? == .bool and parsed.object.get("ok").?.bool;
    if (!ok) {
        const msg = if (parsed == .object) if (parsed.object.get("error")) |e| if (e == .string) e.string else "intercom request failed" else "intercom request failed" else "intercom request failed";
        return r.fail("{s}", .{msg});
    }
}

fn cleanup(i: Instance) void {
    const held = state.lock(i.r, i.state("events.lock") catch return, true) catch return;
    defer held.close(i.r.io);
    std.Io.Dir.cwd().deleteTree(i.r.io, i.config.state_dir) catch {};
}
