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

const strings = @import("util").transcript;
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
        if (id.len > 0 and !m.eq(strings.string(strings.field(strings.field(record, "agent"), "program")), "agy")) try ids.put(id, {});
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
fn less(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}
pub const Projection = struct { api: u8, coordinator_ids: []const []const u8, watchdog_ids: []const []const u8, beads_digest: []const u8, inbox_digest: []const u8, watch_interval_seconds: f64, open_job_labels: []const []const u8 };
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
const Beads = struct { digest: []const u8, labels: []const []const u8 };
const Cache = struct {
    beads_key: ?[]const u8 = null,
    beads: ?Beads = null,
    inbox_key: []const u8 = "",
    inbox_digest: []const u8 = "",
};

fn statRow(i: Instance, path: []const u8, rows: *Rows) !void {
    const st = try Dir.cwd().statFile(i.r.io, path, .{});
    try rows.append(try std.json.Stringify.valueAlloc(i.r.a, .{ path, st.inode, st.size, st.mtime.nanoseconds, st.ctime.nanoseconds }, .{}));
}

// Cache only identifiable local ledgers. If br may discover a parent ledger
// or use an external override, ask it for the logical rows on every poll.
fn beadsKey(i: Instance) !?[]const u8 {
    const r = i.r;
    for (r.env.keys()) |key| {
        if (std.mem.startsWith(u8, key, "BEADS_") or std.mem.startsWith(u8, key, "BR_")) return null;
    }
    const root = try r.path(&.{ i.root, ".beads" });
    var dir = Dir.cwd().openDir(r.io, root, .{ .iterate = true }) catch |err| if (err == error.FileNotFound) return null else return err;
    defer dir.close(r.io);
    var rows = Rows.init(r.a);
    try statRow(i, try @import("process.zig").lookPath(r, i.config.tools.br), &rows);
    var it = dir.iterate();
    var evidence = false;
    while (try it.next(r.io)) |entry| {
        const name = entry.name;
        if (m.eq(name, "redirect")) return null;
        const source = std.mem.endsWith(u8, name, ".db") or std.mem.endsWith(u8, name, ".jsonl");
        const journal = std.mem.endsWith(u8, name, ".db-journal") or std.mem.endsWith(u8, name, ".db-wal");
        if (!source and !journal and !m.eq(name, "metadata.json") and !m.eq(name, "config.yaml")) continue;
        if (entry.kind != .file) return null;
        evidence = evidence or source;
        try statRow(i, try r.path(&.{ root, name }), &rows);
    }
    if (try r.read(try r.path(&.{ root, "metadata.json" }))) |bytes| {
        const meta = r.json(struct { database: []const u8 = "beads.db", jsonl_export: []const u8 = "issues.jsonl" }, bytes) catch return null;
        if (!m.eq(meta.database, std.fs.path.basename(meta.database)) or !std.mem.endsWith(u8, meta.database, ".db") or !m.eq(meta.jsonl_export, std.fs.path.basename(meta.jsonl_export)) or !std.mem.endsWith(u8, meta.jsonl_export, ".jsonl")) return null;
    }
    return if (evidence) try digest(r.a, rows) else null;
}
fn beadsActivity(i: Instance) !Beads {
    const r = i.r;
    const raw = try i.command(i.config.tools.br, &.{ "list", "--status", "all", "--deferred", "--limit", "0", "--json" });
    const v = try r.json(V, raw);
    const list = if (v == .object) v.object.get("issues") orelse return error.InvalidActivity else v;
    if (list != .array) return error.InvalidActivity;
    var rows = Rows.init(r.a);
    var labels = IDs.init(r.a);
    for (list.array.items) |item| {
        try append(i, &rows, item);
        if (m.eq(strings.string(strings.field(item, "status")), "closed")) continue;
        const values = strings.field(item, "labels");
        if (values == .array) for (values.array.items) |value| {
            const label = strings.string(value);
            if (std.mem.startsWith(u8, label, "job:")) try labels.put(label, {});
        };
    }
    return .{ .digest = try digest(r.a, rows), .labels = try sortedIDs(i, labels) };
}
fn inboxFiles(i: Instance) !Rows {
    const r = i.r;
    var paths = Rows.init(r.a);
    for ([_][]const u8{ "workers", "deputies", "intercom" }) |sub| {
        var dir = std.Io.Dir.cwd().openDir(r.io, try r.path(&.{ i.base_state, sub }), .{ .iterate = true }) catch |e| if (e == error.FileNotFound) continue else return e;
        defer dir.close(r.io);
        var walk = try dir.walk(r.a);
        defer walk.deinit();
        while (try walk.next(r.io)) |ent| {
            if (!m.eq(ent.basename, "inbox.jsonl")) continue;
            if (ent.kind != .file) return error.InvalidInbox;
            try paths.append(try r.path(&.{ i.base_state, sub, ent.path }));
        }
    }
    return paths;
}
fn inboxKey(i: Instance, paths: Rows, watchdog_ids: []const []const u8) ![]const u8 {
    var rows = Rows.init(i.r.a);
    try rows.append(try std.json.Stringify.valueAlloc(i.r.a, watchdog_ids, .{}));
    for (paths.items) |path| try statRow(i, path, &rows);
    return digest(i.r.a, rows);
}
fn inboxActivity(i: Instance, paths: Rows, watchdog: IDs) ![]const u8 {
    const r = i.r;
    var rows = Rows.init(r.a);
    for (paths.items) |path| {
        const f = try Dir.cwd().openFile(r.io, path, .{ .follow_symlinks = false });
        defer f.close(r.io);
        var buf: [65536]u8 = undefined;
        var reader = f.reader(r.io, &buf);
        while (try reader.interface.takeDelimiter('\n')) |line| {
            if (line.len == 0) continue;
            const record = try r.json(V, line);
            const t = @import("util").transcript;
            if (m.eq(t.string(t.field(record, "from")), "Jeeves watchdog") or watchdog.contains(t.string(t.field(record, "from_id")))) continue;
            try append(i, &rows, record);
        }
    }
    return digest(r.a, rows);
}
pub fn project(i: Instance) !Projection {
    const r = i.r;
    const watchdog = try watchdogIDs(i);
    var coordinators = std.StringHashMap(void).init(r.a);
    try coordinatorIDs(i, try r.path(&.{ r.env.get("HOME").?, ".claude/sessions" }), &coordinators);
    const watchdog_ids = try sortedIDs(i, watchdog);
    const path = try i.state("activity-cache-v1.json");
    const cache = blk: {
        var guard = r.guardDiagnostic();
        defer guard.deinit();
        const bytes = (r.read(path) catch null) orelse break :blk Cache{};
        break :blk r.json(Cache, bytes) catch Cache{};
    };
    const bk = blk: {
        var guard = r.guardDiagnostic();
        defer guard.deinit();
        break :blk beadsKey(i) catch null;
    };
    const paths = try inboxFiles(i);
    const ik = try inboxKey(i, paths, watchdog_ids);
    const beads_hit = bk != null and cache.beads_key != null and cache.beads != null and m.eq(bk.?, cache.beads_key.?);
    const inbox_hit = m.eq(ik, cache.inbox_key);
    const beads = if (beads_hit) cache.beads.? else try beadsActivity(i);
    const inbox = if (inbox_hit) cache.inbox_digest else try inboxActivity(i, paths, watchdog);
    // Never stamp a calculation with metadata sampled only AFTER the read.
    if ((!beads_hit and bk != null) or !inbox_hit) {
        var guard = r.guardDiagnostic();
        defer guard.deinit();
        const stable_bk = if (bk != null and (beads_hit or m.eq(bk.?, (beadsKey(i) catch null) orelse ""))) bk else null;
        const stable_ik = inbox_hit or m.eq(ik, inboxKey(i, paths, watchdog_ids) catch "");
        const next: Cache = .{ .beads_key = stable_bk, .beads = if (stable_bk != null) beads else null, .inbox_key = if (stable_ik) ik else "", .inbox_digest = inbox };
        @import("util").files.atomicJSON(r, path, next) catch {};
    }
    return .{ .api = 1, .watch_interval_seconds = i.config.watch.interval_seconds orelse 600, .open_job_labels = beads.labels, .coordinator_ids = try sortedIDs(i, coordinators), .watchdog_ids = watchdog_ids, .beads_digest = beads.digest, .inbox_digest = inbox };
}
