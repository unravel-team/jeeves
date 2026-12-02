// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const V = std.json.Value;
const Rows = std.array_list.Managed([]const u8);
const m = @import("plugin_manifest.zig");
const less = @import("vcs.zig").less;
const activity = @import("learning_activity.zig");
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
fn ids(i: Instance, map: std.StringHashMap(void)) ![]const []const u8 {
    var rows = Rows.init(i.r.a);
    var it = map.keyIterator();
    while (it.next()) |k| try rows.append(k.*);
    std.mem.sort([]const u8, rows.items, {}, less);
    return rows.items;
}
pub fn project(i: Instance) !Projection {
    const r = i.r;
    const watchdog = try activity.watchdogIDs(i);
    var coordinators = std.StringHashMap(void).init(r.a);
    try activity.coordinatorIDs(i, try r.path(&.{ r.env.get("HOME").?, ".claude/sessions" }), &coordinators);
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
    return .{ .api = 1, .coordinator_ids = try ids(i, coordinators), .watchdog_ids = try ids(i, watchdog), .beads_digest = beads, .inbox_digest = try digest(r.a, rows) };
}
