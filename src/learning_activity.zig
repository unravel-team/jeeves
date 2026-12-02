// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
//! File evidence with identified coordinator and watchdog output removed.
//! Polling and a live PID are not user activity.
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const state = @import("state.zig");
const Dir = std.Io.Dir;
const Clock = struct { fingerprint: []const u8, quiet_since: f64, checked_at: f64, dispatched: bool = false };
pub const Sources = struct { pi: []const u8 = "", claude: []const u8 = "", claude_live: []const u8 = "", agy: []const u8 = "" };
const Kind = enum { session, live, inbox };

const strings = @import("transcript.zig");
const IDs = std.StringHashMap(void);
pub fn watchdogIDs(i: Instance) !IDs {
    var ids: IDs = .init(i.r.a);
    if (try i.r.read(try i.state("watchdog-sessions.jsonl"))) |bytes| {
        var lines = std.mem.tokenizeScalar(u8, bytes, '\n');
        while (lines.next()) |line| {
            const record = try i.r.json(std.json.Value, line);
            const id = strings.string(strings.field(record, "session_id"));
            if (id.len > 0) try ids.put(id, {});
        }
    }
    if (try i.r.read(try i.state("watchdog.json"))) |bytes| {
        const record = try i.r.json(std.json.Value, bytes);
        const id = strings.string(strings.field(record, "agent_session_id"));
        if (id.len > 0) try ids.put(id, {});
    }
    return ids;
}
fn coordinatorName(i: Instance, names: *IDs, path: []const u8, name: []const u8) !void {
    if (try i.r.read(path)) |bytes| {
        const receipt = try i.r.json(std.json.Value, bytes);
        // Terminal session_id is not a Claude transcript ID. Only use the
        // receipt to corroborate the role's home, then resolve its named live record.
        if (std.mem.eql(u8, strings.string(strings.field(receipt, "cwd")), i.root)) try names.put(name, {});
    }
}
pub fn coordinatorIDs(i: Instance, root: []const u8, ids: *IDs) !void {
    // Also exclude explicitly recorded coordinator sessions (e.g., agy conversation IDs).
    if (try i.r.read(try i.r.path(&.{ i.base_state, "coordinator-sessions.jsonl" }))) |bytes| {
        var lines = std.mem.tokenizeScalar(u8, bytes, '\n');
        while (lines.next()) |line| {
            const record = i.r.json(std.json.Value, line) catch continue;
            const id = strings.string(strings.field(record, "session_id"));
            if (id.len > 0) try ids.put(id, {});
            const conv = strings.string(strings.field(record, "conversation_id"));
            if (conv.len > 0) try ids.put(conv, {});
        }
    }
    if (root.len == 0) return;
    var names: IDs = .init(i.r.a);
    try coordinatorName(i, &names, try i.r.path(&.{ i.base_state, "manager.json" }), i.main_name);
    var deputies = Dir.cwd().openDir(i.r.io, try i.r.path(&.{ i.base_state, "deputies" }), .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => null,
        else => return err,
    };
    if (deputies) |*dir| {
        defer dir.close(i.r.io);
        var it = dir.iterate();
        while (try it.next(i.r.io)) |entry| {
            if (entry.kind != .directory) continue;
            try coordinatorName(i, &names, try i.r.path(&.{ i.base_state, "deputies", entry.name, "manager.json" }), try std.fmt.allocPrint(i.r.a, "{s}-{s}", .{ i.main_name, entry.name }));
        }
    }
    var dir = Dir.cwd().openDir(i.r.io, root, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };
    defer dir.close(i.r.io);
    var walk = try dir.walk(i.r.a);
    defer walk.deinit();
    while (try walk.next(i.r.io)) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.basename, ".json")) continue;
        const bytes = try entry.dir.readFileAlloc(i.r.io, entry.basename, i.r.a, .limited(65536));
        const record = i.r.json(std.json.Value, bytes) catch continue;
        const id = strings.string(strings.field(record, "sessionId"));
        if (id.len > 0 and names.contains(strings.string(strings.field(record, "name"))) and std.mem.eql(u8, strings.string(strings.field(record, "cwd")), i.root)) try ids.put(id, {});
    }
}
pub fn sessionPath(path: []const u8, ids: IDs) bool {
    // Claude tool results and subagent transcripts belong to the enclosing
    // session UUID directory, even when their own filenames have unrelated IDs.
    var components = std.mem.splitScalar(u8, std.fs.path.dirname(path) orelse "", '/');
    while (components.next()) |component| if (ids.contains(component)) return true;
    const stem = std.fs.path.stem(std.fs.path.basename(path));
    var it = ids.keyIterator();
    while (it.next()) |id| {
        if (std.mem.eql(u8, stem, id.*)) return true;
        if (stem.len > id.len and std.mem.endsWith(u8, stem, id.*) and stem[stem.len - id.len - 1] == '_') return true;
    }
    return false;
}
fn inbox(i: Instance, dir: Dir, name: []const u8, ids: IDs) !?[32]u8 {
    const file = try dir.openFile(i.r.io, name, .{});
    defer file.close(i.r.io);
    var buffer: [65536]u8 = undefined;
    var reader = file.reader(i.r.io, &buffer);
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    var any = false;
    var arena = std.heap.ArenaAllocator.init(i.r.a);
    defer arena.deinit();
    var local = i.r.*;
    while (try reader.interface.takeDelimiter('\n')) |line| {
        if (line.len == 0) continue;
        _ = arena.reset(.retain_capacity);
        local.a = arena.allocator();
        const record = local.json(std.json.Value, line) catch .null;
        const sender = strings.string(strings.field(record, "from"));
        const id = strings.string(strings.field(record, "from_id"));
        if (std.mem.eql(u8, sender, "Jeeves watchdog") or ids.contains(id)) continue;
        hash.update(line);
        hash.update("\n");
        any = true;
    }
    return if (any) hash.finalResult() else null;
}
fn tree(i: Instance, root: []const u8, kind: Kind, ids: IDs, rows: *std.array_list.Managed([]const u8)) !void {
    if (root.len == 0) return;
    var dir = Dir.cwd().openDir(i.r.io, root, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };
    defer dir.close(i.r.io);
    var walk = try dir.walk(i.r.a);
    defer walk.deinit();
    while (try walk.next(i.r.io)) |entry| {
        if (entry.kind != .file) continue;
        if (kind == .inbox) {
            if (!std.mem.eql(u8, entry.basename, "inbox.jsonl")) continue;
            if (try inbox(i, entry.dir, entry.basename, ids)) |digest| try rows.append(try std.json.Stringify.valueAlloc(i.r.a, .{ root, entry.path, std.fmt.bytesToHex(digest, .lower) }, .{}));
            continue;
        }
        if (sessionPath(entry.path, ids)) continue;
        if (kind == .live and std.mem.endsWith(u8, entry.basename, ".json")) {
            const bytes = try entry.dir.readFileAlloc(i.r.io, entry.basename, i.r.a, .limited(65536));
            const record = i.r.json(std.json.Value, bytes) catch .null;
            if (ids.contains(strings.string(strings.field(record, "sessionId")))) continue;
        }
        const st = try entry.dir.statFile(i.r.io, entry.basename, .{ .follow_symlinks = false });
        try rows.append(try std.json.Stringify.valueAlloc(i.r.a, .{ root, entry.path, st.size, st.mtime.nanoseconds, st.ctime.nanoseconds, st.inode }, .{}));
    }
}
fn less(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}
pub fn sourceRows(i: Instance, sources: Sources, ids: IDs, rows: *std.array_list.Managed([]const u8)) !void {
    for ([_][]const u8{ sources.pi, sources.claude, sources.agy, sources.claude_live }, 0..) |root, n| {
        if (root.len == 0) continue;
        if ((try Dir.cwd().statFile(i.r.io, root, .{})).kind != .directory) return error.NotDir;
        try tree(i, root, if (n == 3) .live else .session, ids, rows);
    }
}
fn fingerprint(i: Instance, sources: Sources) ![]const u8 {
    var rows: std.array_list.Managed([]const u8) = .init(i.r.a);
    const watchdog_ids = try watchdogIDs(i);
    var session_ids = try watchdog_ids.clone();
    try coordinatorIDs(i, sources.claude_live, &session_ids);
    for ([_][]const u8{ sources.pi, sources.claude, sources.agy }) |root| try tree(i, root, .session, session_ids, &rows);
    try tree(i, sources.claude_live, .live, session_ids, &rows);
    // Coordinator messages remain activity; only watchdog messages are automated.
    for ([_][]const u8{ "intercom", "deputies", "workers" }) |part| try tree(i, try i.r.path(&.{ i.base_state, part }), .inbox, watchdog_ids, &rows);
    // Logical records, not SQLite/WAL mtimes: a read-only poll must not rearm itself.
    const bytes = try i.command(i.config.tools.br, &.{ "list", "--status", "all", "--deferred", "--limit", "0", "--json" });
    const issues = try i.r.json(std.json.Value, bytes);
    const list = if (issues == .array) issues else if (issues == .object) issues.object.get("issues") orelse return error.InvalidBeadsActivity else return error.InvalidBeadsActivity;
    if (list != .array) return error.InvalidBeadsActivity;
    for (list.array.items) |issue| try rows.append(try std.json.Stringify.valueAlloc(i.r.a, issue, .{}));
    std.mem.sort([]const u8, rows.items, {}, less);
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    for (rows.items) |row| {
        hash.update(row);
        hash.update("\x00");
    }
    return i.r.a.dupe(u8, &std.fmt.bytesToHex(hash.finalResult(), .lower));
}

pub fn observe(i: Instance, sources: Sources) !struct { due: bool, quiet_since: f64 } {
    const path = try i.state("session-learning/activity.json");
    // Unreadable evidence must not count as quiet time on the next poll.
    errdefer Dir.cwd().deleteFile(i.r.io, path) catch {};
    const now = i.r.now();
    const current = try fingerprint(i, sources);
    const prior: ?Clock = if (try i.r.read(path)) |bytes| try i.r.json(Clock, bytes) else null;
    var clock: Clock = .{ .fingerprint = current, .quiet_since = now, .checked_at = now };
    if (prior) |old| if (now >= old.checked_at and std.mem.eql(u8, current, old.fingerprint)) {
        clock.quiet_since = old.quiet_since;
        clock.dispatched = old.dispatched;
    };
    try state.atomicJSON(i.r, path, clock);
    return .{ .due = !clock.dispatched and now - clock.quiet_since >= 7200, .quiet_since = clock.quiet_since };
}
/// A dispatch or an empty-window skip consumes this unchanged quiet period.
pub fn consume(i: Instance) !void {
    const path = try i.state("session-learning/activity.json");
    var clock = try i.r.json(Clock, try i.r.readRequired(path));
    clock.dispatched = true;
    try state.atomicJSON(i.r, path, clock);
}
