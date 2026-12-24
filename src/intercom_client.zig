// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const Runtime = @import("runtime.zig").Runtime;
const state = @import("util").files;

const eql = std.mem.eql;
const workers = @import("workers.zig");
const scopes = @import("worker_intercom.zig");
const start = @import("start.zig");
const watchdog = @import("watchdog.zig");
const Str = []const u8;
const limit = 256 * 1024;
const inbox = "intercom/inbox.jsonl";
const Peer = struct {
    name: Str,
    id: Str,
    cwd: Str,
    kind: Str,
    pid: i32 = 0,
    model: Str = "jeeves",
    status: Str = "offline",
    attached: bool = false,
    self: bool = false,
};
const Target = struct { peer: Peer, path: Str, claim: ?workers.Claim = null };

fn manager(i: Instance) !?Target {
    const receipt = try start.readReceipt(i);
    const heartbeat = try @import("watch.zig").readHeartbeat(i);
    const main = i.deputy.len == 0;
    if (!main and receipt == null and heartbeat == null) return null;
    var pid: i32 = if (receipt) |rec| rec.pid else 0;
    if (heartbeat) |h| {
        if (h.enabled and h.pid > 1 and start.alive(h.pid)) pid = h.pid;
    }
    return .{ .path = try i.state(inbox), .peer = .{
        .name = i.config.identity.name,
        .id = i.config.identity.session_id,
        .cwd = i.root,
        .kind = if (main) "manager" else "deputy",
        .pid = pid,
    } };
}

fn worker(i: Instance, name: Str, session: Str, kind: Str, cwd: Str, claim: ?workers.Claim, attached: bool) !Target {
    const scope = try scopes.workerScope(i, name, session);
    return .{ .path = try scope.state(inbox), .claim = claim, .peer = .{
        .name = name,
        .id = scope.config.identity.session_id,
        .kind = kind,
        .cwd = cwd,
        .pid = if (claim) |c| c.pid else 0,
        .attached = attached,
    } };
}

fn roster(original: Instance) ![]Target {
    var main = original;
    main.deputy = "";
    main.config.state_dir = main.base_state;
    main.config.identity.name = main.main_name;
    main.config.identity.session_id = main.main_session_id;
    const r = main.r;
    var targets: std.array_list.Managed(Target) = .init(r.a);
    try targets.append((try manager(main)).?);
    const path = try main.state("deputies");
    if (std.Io.Dir.cwd().openDir(r.io, path, .{ .iterate = true })) |dir_| {
        var dir = dir_;
        defer dir.close(r.io);
        var it = dir.iterate();
        while (try it.next(r.io)) |entry| {
            if (entry.kind != .directory) continue;
            const deputy = try @import("instance.zig").deputyScope(main, entry.name);
            if (try manager(deputy)) |peer| try targets.append(peer);
        }
    } else |err| if (err != error.FileNotFound) return err;
    for (try workers.loadAll(main)) |rec| {
        if (rec.agent_session_id.len != 0) try targets.append(try worker(main, rec.name, rec.agent_session_id, @tagName(rec.role), rec.cwd, rec.claim, rec.attached_at != null));
    }
    if (try r.read(try main.state("watchdog.json"))) |bytes| {
        const run = try r.json(watchdog.Run, bytes);
        if (run.agent_session_id) |session| try targets.append(try worker(main, watchdog.tab, session, "watchdog", main.root, run.claim, run.attached_at != null));
    }
    return targets.items;
}

fn live(i: Instance, target: Target) bool {
    if (target.peer.pid <= 1) return false;
    const guard = i.r.guardDiagnostic();
    defer guard.deinit();
    if (target.claim) |c| return c.alive(i) catch false;
    return start.managerAlive(i, target.peer.pid);
}

const Ask = struct { text: Str = "", from_id: Str = "", enqueued_at: f64 = 0, expects_reply: bool = false, id: Str = "", reply_to: ?Str = null };

// Scan complete records only. Keep memory bounded even for a long-lived manager.
fn find(r: *Runtime, path: Str, id: Str, match: enum { ask, reply, alerts }) !?Ask {
    var alerts: usize = 0;
    const file = std.Io.Dir.cwd().openFile(r.io, path, .{}) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };
    defer file.close(r.io);
    const buf = try r.a.alloc(u8, limit);
    var reader = std.Io.File.Reader.init(file, r.io, buf);
    while (true) {
        const line = reader.interface.takeDelimiterInclusive('\n') catch |err| switch (err) {
            error.EndOfStream => return null,
            else => return err,
        };
        if (std.mem.indexOf(u8, line, id) == null) continue;
        const row = std.json.parseFromSliceLeaky(Ask, r.a, line, .{ .allocate = .alloc_always, .ignore_unknown_fields = true }) catch |err| switch (err) {
            error.OutOfMemory => return err,
            // A sealed crash tail is not a record. `events` reports it.
            else => continue,
        };
        if (match == .alerts) {
            if (eql(u8, row.from_id, id) and std.mem.startsWith(u8, row.text, "watchdog ")) alerts += 1;
            if (alerts >= 3) return row;
        } else if (match == .reply) {
            if (eql(u8, row.reply_to orelse "", id)) return row;
        } else if (row.expects_reply and eql(u8, row.id, id)) return row;
    }
}

// A writer that died during its append leaves bytes with no newline. The
// caller holds the inbox lock, so no live writer owns those bytes. End that
// line in place. The bytes stay in the file as evidence, on a line of their
// own, and the next record starts on a new line.
fn seal(r: *Runtime, held: std.Io.File) !u64 {
    const end = try held.length(r.io);
    if (end == 0) return 0;
    var last: [1]u8 = undefined;
    if (try held.readPositional(r.io, &.{&last}, end - 1) != 1) return error.InputOutput;
    if (last[0] == '\n') return end;
    try held.writePositionalAll(r.io, "\n", end);
    return end + 1;
}

const Result = struct {
    ok: bool = true,
    v: u8 = 1,
    sessions: ?[]Peer = null,
    delivery: ?Str = null,
    id: ?Str = null,
    command_started_at: f64 = 0,
    command_finished_at: f64 = 0,
    elapsed_ms: i64 = 0,
    dispatch_started_at: f64 = 0,
    dispatch_finished_at: f64 = 0,
    dispatch_elapsed_ms: i64 = 0,
};

fn dispatch(i: Instance, targets: []Target, sub: Str, to: ?Str, id: ?Str, message: Str, silent: bool) !Result {
    const r = i.r;
    const sender = i.config.identity;
    if (eql(u8, sub, "list")) {
        const rows = try r.a.alloc(Peer, targets.len);
        for (targets, rows) |target, *row| {
            row.* = target.peer;
            row.self = eql(u8, row.id, sender.session_id);
            if (live(i, target)) row.status = "live";
        }
        return .{ .sessions = rows };
    }
    const ask = if (id) |key| (try find(r, try i.state(inbox), key, .ask)) orelse return r.fail("unknown inbound ask", .{}) else null;
    const dest = if (ask) |a| a.from_id else to.?;
    var matched: ?Target = null;
    for (targets) |target| {
        if (eql(u8, target.peer.id, dest) or (ask == null and eql(u8, target.peer.name, dest))) {
            if (matched != null) return r.fail("ambiguous intercom peer: {s}", .{dest});
            matched = target;
        }
    }
    const target = matched orelse return r.fail("unknown intercom peer: {s}", .{dest});
    const online = live(i, target);
    var random: [16]u8 = undefined;
    try r.io.randomSecure(&random);
    const key = try std.fmt.allocPrint(r.a, "{x}", .{&random});

    const now = r.now();
    const event = .{
        .v = 1,
        .event = "message",
        .enqueued_at = now,
        .at = try @import("util").rfc3339.formatTime(r, @intFromFloat(now)),
        .id = key,
        .from = sender.name,
        .from_id = sender.session_id,
        .cwd = if (r.env.get("JEEVES_WORKER_NAME") != null) try std.process.currentPathAlloc(r.io, r.a) else i.root,
        .reply_to = id,
        .expects_reply = eql(u8, sub, "ask"),
        .no_wake = silent,
        .text = message,
    };
    const bytes = try std.json.Stringify.valueAlloc(r.a, event, .{ .emit_null_optional_fields = false });
    if (bytes.len >= limit) return r.fail("message must fit in a 256 KiB JSON line", .{});
    const line = try std.mem.concat(r.a, u8, &.{ bytes, "\n" });
    // Serialize only the check-and-append. Never hold two inbox locks.
    const held = try state.lock(r, target.path, true);
    defer held.close(r.io);
    const end = try seal(r, held);
    if (eql(u8, sender.name, watchdog.tab) and std.mem.startsWith(u8, message, "watchdog ") and
        try find(r, target.path, sender.session_id, .alerts) != null) return r.fail("watchdog alert limit reached", .{});
    if (ask) |a| {
        if (try find(r, target.path, id.?, .reply) != null) return r.fail("ask already answered", .{});
        if (r.now() - a.enqueued_at >= 600) return r.fail("ask expired", .{});
    }
    try held.writePositionalAll(r.io, line, end);
    // `stored` means that the whole line reached the file and fsync returned.
    // The record then survives a crash of this process, of the recipient and
    // of the operating system. fsync on macOS does not flush the drive cache,
    // so a sudden loss of power can still lose the newest records. Any failure
    // above returns an error and no receipt. The next writer seals what a
    // failed write leaves behind.
    try held.sync(r.io);
    if (end == 0) {
        var dir = try std.Io.Dir.cwd().openDir(r.io, std.fs.path.dirname(target.path).?, .{});
        defer dir.close(r.io);
        try (std.Io.File{ .handle = dir.handle, .flags = .{ .nonblocking = false } }).sync(r.io);
    }
    return .{ .id = key, .delivery = if (online) "stored, recipient live" else "stored" };
}

fn readStdinText(r: *Runtime) ![]const u8 {
    var buffer: [4096]u8 = undefined;
    var reader = std.Io.File.Reader.init(.stdin(), r.io, &buffer);
    const raw = try reader.interface.allocRemaining(r.a, .limited(limit));
    return std.mem.trimEnd(u8, raw, " \t\r\n");
}

pub fn intercom(original: Instance, args: []const Str, out: *std.Io.Writer) !void {
    const r = original.r;
    const sub = if (args.len == 0) "" else args[0];
    if (!eql(u8, sub, "list") and !eql(u8, sub, "send") and !eql(u8, sub, "ask") and !eql(u8, sub, "reply"))
        return r.usage("usage: jeeves intercom <list|send|ask|reply>", .{});
    const rest = args[1..];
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
    var message: Str = "";
    if (!eql(u8, sub, "list")) {
        if (eql(u8, sub, "reply")) {
            if (id == null or id.?.len == 0) return r.usage("--id is required", .{});
        } else if (to == null or to.?.len == 0) return r.usage("--to is required", .{});
        const raw = text_val orelse "";
        message = if (eql(u8, raw, "-")) try readStdinText(r) else raw;
        if (message.len == 0) return r.usage("--text is required (use - to read stdin)", .{});
    }
    const scope = try scopes.resolve(original);
    try @import("detection.zig").validateIntercom(original);
    const timer = @import("runtime.zig").Timer.start(r.io);
    var result = try dispatch(scope.instance, try roster(original), sub, to, id, message, no_wake);
    result.dispatch_started_at = timer.started_at;
    result.dispatch_finished_at = r.now();
    result.dispatch_elapsed_ms = timer.elapsed(r.io);
    result.command_started_at = command.started_at;
    result.command_finished_at = r.now();
    result.elapsed_ms = command.elapsed(r.io);
    try std.json.Stringify.value(result, .{ .emit_null_optional_fields = false }, out);
    try out.writeByte('\n');
}
