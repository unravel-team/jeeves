// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
//! File evidence with identified coordinator and watchdog output removed.
//! Polling and a live PID are not user activity.
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const Rows = std.array_list.Managed([]const u8);
const V = std.json.Value;
const m = @import("plugin_manifest.zig");
const Dir = std.Io.Dir;
pub const Sources = struct { pi: []const u8 = "", claude: []const u8 = "", claude_live: []const u8 = "", agy: []const u8 = "" };
const Kind = enum { session, live };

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
pub const Projection = struct { api: u8, coordinator_ids: []const []const u8, watchdog_ids: []const []const u8, beads_digest: []const u8, inbox_digest: []const u8 };
fn canonical(a: std.mem.Allocator, v: V) anyerror!V {
    switch (v) {
        .object => |obj| {
            var sorted: V = .{ .object = .empty };
            const keys = try a.dupe([]const u8, obj.keys());
            std.mem.sort([]const u8, keys, {}, less);
            for (keys) |k| try sorted.object.put(a, k, try canonical(a, obj.get(k).?));
            return sorted;
        },
        .array => |arr| {
            var sorted: V = .{ .array = .init(a) };
            for (arr.items) |item| try sorted.array.append(try canonical(a, item));
            return sorted;
        },
        else => return v,
    }
}
pub fn digest(a: std.mem.Allocator, rows: Rows) ![]const u8 {
    std.mem.sort([]const u8, rows.items, {}, less);
    var h = std.crypto.hash.sha2.Sha256.init(.{});
    for (rows.items) |row| {
        h.update(row);
        h.update("\n");
    }
    return a.dupe(u8, &std.fmt.bytesToHex(h.finalResult(), .lower));
}
fn append(i: Instance, rows: *Rows, record: V) !void {
    if (record != .object) return error.InvalidActivity;
    try rows.append(try std.json.Stringify.valueAlloc(i.r.a, try canonical(i.r.a, record), .{}));
}
fn sortedIDs(i: Instance, map: std.StringHashMap(void)) ![]const []const u8 {
    var rows = Rows.init(i.r.a);
    var it = map.keyIterator();
    while (it.next()) |k| try rows.append(k.*);
    std.mem.sort([]const u8, rows.items, {}, less);
    return rows.items;
}
pub fn project(i: Instance) !Projection {
    const r = i.r;
    const watchdog = try watchdogIDs(i);
    var coordinators = std.StringHashMap(void).init(r.a);
    try coordinatorIDs(i, try r.path(&.{ r.env.get("HOME").?, ".claude/sessions" }), &coordinators);
    const raw = try i.command(i.config.tools.br, &.{ "list", "--status", "all", "--deferred", "--limit", "0", "--json" });
    const v = try r.json(V, raw);
    const list = if (v == .object) v.object.get("issues") orelse return error.InvalidActivity else v;
    if (list != .array) return error.InvalidActivity;
    var rows = Rows.init(r.a);
    for (list.array.items) |item| try append(i, &rows, item);
    const beads = try digest(r.a, rows);
    rows.clearRetainingCapacity();
    for ([_][]const u8{ "workers", "deputies", "intercom" }) |sub| {
        var dir = std.Io.Dir.cwd().openDir(r.io, try r.path(&.{ i.base_state, sub }), .{ .iterate = true }) catch |e| if (e == error.FileNotFound) continue else return e;
        defer dir.close(r.io);
        var walk = try dir.walk(r.a);
        defer walk.deinit();
        while (try walk.next(r.io)) |ent| {
            if (!m.eq(ent.basename, "inbox.jsonl")) continue;
            if (ent.kind != .file) return error.InvalidInbox;
            const f = try ent.dir.openFile(r.io, ent.basename, .{ .follow_symlinks = false });
            defer f.close(r.io);
            var buf: [65536]u8 = undefined;
            var reader = f.reader(r.io, &buf);
            while (try reader.interface.takeDelimiter('\n')) |line| {
                if (line.len == 0) continue;
                const record = try r.json(V, line);
                const t = @import("transcript.zig");
                if (m.eq(t.string(t.field(record, "from")), "Jeeves watchdog") or watchdog.contains(t.string(t.field(record, "from_id")))) continue;
                try append(i, &rows, record);
            }
        }
    }
    return .{ .api = 1, .coordinator_ids = try sortedIDs(i, coordinators), .watchdog_ids = try sortedIDs(i, watchdog), .beads_digest = beads, .inbox_digest = try digest(r.a, rows) };
}
