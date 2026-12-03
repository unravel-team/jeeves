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
pub const Projection = struct { api: u8, coordinator_ids: []const []const u8, watchdog_ids: []const []const u8, beads_digest: []const u8, inbox_digest: []const u8, watch_interval_seconds: f64, open_job_labels: []const []const u8 };
pub fn digest(a: std.mem.Allocator, rows: Rows) ![]const u8 {
    std.mem.sort([]const u8, rows.items, {}, less);
    var h = std.crypto.hash.sha2.Sha256.init(.{});
    for (rows.items) |row| {
        h.update(row);
        h.update("\n");
    }
    return a.dupe(u8, &std.fmt.bytesToHex(h.finalResult(), .lower));
}
pub fn project(i: Instance) !Projection {
    const bin = i.r.env.get("JEEVES_BIN") orelse return error.MissingJeevesBinary;
    const raw = try i.command(bin, &.{ "--home", i.root, "activity", "--json" });
    const result = try i.r.json(Projection, raw);
    if (result.api != 1) return error.UnsupportedActivityVersion;
    return result;
}
