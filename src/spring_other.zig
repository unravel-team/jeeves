// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const spring = @import("spring_clean.zig");
const walk = @import("spring_walk.zig");
const V = spring.V;
const Other = struct {
    s: *spring.Scan,
    rows: std.array_list.Managed(V),
    seen: std.StringHashMap(void),
    partial: usize = 0,
    size_deadline: i128,
    fn size(bytes: *u64, e: spring.Entry) !bool {
        if (e.stat.kind == .file) bytes.* += e.stat.size;
        return true;
    }
    fn add(o: *Other, kind: []const u8, path: []const u8) !void {
        if (o.s.expired() or o.seen.contains(path)) return;
        try o.seen.put(path, {});
        const st = std.Io.Dir.cwd().statFile(o.s.i.r.io, path, .{ .follow_symlinks = false }) catch |err| {
            if (err != error.FileNotFound) try o.s.problem(path, "cannot stat inventory item");
            return;
        };
        if (st.kind == .sym_link) return;
        var bytes: u64 = st.size;
        var stats: walk.Stats = .{ .entries = 1 };
        if (st.kind == .directory) {
            bytes = 0;
            if (spring.clock(o.s.i) >= o.size_deadline) stats = .{ .complete = false, .limit = "time_budget" } else stats = try walk.bounded(o.s, path, @min(100000000, o.size_deadline - spring.clock(o.s.i)), 5000, &bytes, size);
            if (stats.entries == 0 and stats.complete) {
                stats.complete = false;
                stats.limit = "unreadable_path";
            }
        }
        var row = try spring.maps.value(o.s.i, .{ .kind = kind, .path = path, .bytes = bytes, .size_complete = stats.complete, .size_entries = stats.entries, .size_limit = stats.limit, .modified = try @import("session_learning.zig").formatTime(o.s.i.r, @intCast(@divFloor(st.mtime.nanoseconds, 1000000000))), .flags = @as([]const []const u8, &.{}) });
        if (st.mtime.nanoseconds < o.s.since) try spring.appendFlag(o.s.i, &row, "old_directory_mtime_not_usage_proof");
        if (!stats.complete) {
            o.partial += 1;
            try spring.appendFlag(o.s.i, &row, "size_lower_bound");
        }
        try o.rows.append(row);
    }
    fn stale(o: *Other, e: spring.Entry) !bool {
        if (e.path.len > o.s.tree.len and std.mem.count(u8, e.path[o.s.tree.len + 1 ..], "/") >= 2 and e.stat.kind == .directory and (std.mem.eql(u8, e.name, "node_modules") or std.mem.eql(u8, e.name, ".venv")) and e.stat.mtime.nanoseconds < o.s.since) try o.add("stale_rebuildable_candidate", e.path);
        return !walk.excluded(e.name);
    }
    fn broken(o: *Other, e: spring.Entry) !bool {
        if (e.stat.kind == .sym_link) {
            _ = std.Io.Dir.cwd().statFile(o.s.i.r.io, e.path, .{}) catch |err| {
                if (err == error.FileNotFound) try o.rows.append(try spring.maps.value(o.s.i, .{ .kind = "broken_symlink", .path = e.path, .flags = &[_][]const u8{"broken_link"} })) else try o.s.problem(e.path, "cannot inspect symlink");
            };
        }
        return !walk.excluded(e.name);
    }
    fn locks(o: *Other, e: spring.Entry) !bool {
        if (e.stat.kind == .file and std.mem.endsWith(u8, e.name, ".lock")) {
            var row = try spring.maps.value(o.s.i, .{ .kind = "jeeves_lock", .path = e.path, .flags = @as([]const []const u8, &.{}), .owner = "unknown; lock filename does not prove a stale lock" });
            const f = std.Io.Dir.cwd().openFile(o.s.i.r.io, e.path, .{}) catch {
                try o.s.problem(e.path, "cannot read lock owner");
                try o.rows.append(row);
                return true;
            };
            defer f.close(o.s.i.r.io);
            var buffer: [128]u8 = undefined;
            const n = f.readPositionalAll(o.s.i.r.io, &buffer, 0) catch 0;
            var parts = std.mem.tokenizeAny(u8, buffer[0..n], " \t\r\n");
            const pid = std.fmt.parseInt(i32, parts.next() orelse "", 10) catch 0;
            if (pid > 0) {
                const alive = @import("start.zig").alive(pid);
                try spring.maps.put(o.s.i, &row, "pid", pid);
                try spring.maps.put(o.s.i, &row, "pid_alive", alive);
                if (!alive) try spring.appendFlag(o.s.i, &row, "dead_pid_evidence_not_cleanup_authority");
            }
            try o.rows.append(row);
        }
        return !walk.excluded(e.name);
    }
};
const Children = struct {
    root: []const u8,
    paths: std.array_list.Managed([]const u8),
    fn visit(c: *Children, e: spring.Entry) !bool {
        if (std.mem.eql(u8, c.root, e.path)) return true;
        try c.paths.append(e.path);
        return false;
    }
};
fn discover(s: *spring.Scan, root: []const u8, budget: i128, limit: usize, context: anytype, comptime visit: anytype) !void {
    const stats = try walk.bounded(s, root, budget, limit, context, visit);
    if (!stats.complete and !std.mem.eql(u8, stats.limit, "unreadable_path")) try s.problem(root, "directory discovery capped; inventory is partial");
}
pub fn run(s: *spring.Scan) ![]V {
    var o: Other = .{ .s = s, .rows = .init(s.i.r.a), .seen = .init(s.i.r.a), .size_deadline = spring.clock(s.i) + 3000000000 };
    for ([_][]const u8{ "Library/Caches", "Library/Logs" }) |rel| {
        const root = try s.path(rel);
        var children: Children = .{ .root = root, .paths = .init(s.i.r.a) };
        try discover(s, root, 500000000, 2000, &children, Children.visit);
        for (children.paths.items) |path| try o.add(rel, path);
    }
    for ([_][]const u8{ ".npm", ".bun/install/cache", ".pnpm-store", "Library/pnpm/store", "go/pkg/mod", ".cache/go-build", ".claude/projects", ".pi/agent/sessions", ".codex/sessions", ".claude/logs", ".pi/agent/logs" }) |rel| try o.add("cache_or_agent_state", try s.path(rel));
    const queries = [_][]const []const u8{ &.{ "go", "env", "GOCACHE", "GOMODCACHE" }, &.{ "npm", "config", "get", "cache" }, &.{ "pnpm", "store", "path" } };
    for (queries) |args| if (try s.command(args)) |text| {
        var paths = std.mem.splitScalar(u8, std.mem.trim(u8, text, " \t\r\n"), '\n');
        while (paths.next()) |path| if (std.fs.path.isAbsolute(path)) {
            try o.add("configured_cache", path);
        };
    };
    try discover(s, s.tree, 3000000000, 20000, &o, Other.stale);
    for ([_][]const u8{ ".claude/skills", ".agents", ".pi/agent/skills", "Library/LaunchAgents" }) |rel| try discover(s, try s.path(rel), 250000000, 5000, &o, Other.broken);
    if ((try spring.program(s, "docker")).exists) if (try s.command(&.{ "docker", "--host", "unix:///var/run/docker.sock", "image", "ls", "--format", "{{json .}}" })) |text| {
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |line| {
            const v = s.i.r.json(V, line) catch continue;
            if (v != .object) continue;
            var row = try spring.maps.value(s.i, .{ .kind = "docker_image", .usage = "unknown" });
            for ([_][]const u8{ "id", "size", "created" }, [_][]const u8{ "ID", "Size", "CreatedAt" }) |to, from| try row.object.put(s.i.r.a, to, spring.field(v, from));
            try o.rows.append(row);
        }
    };
    if ((try spring.program(s, "brew")).exists) if (try s.command(&.{ "brew", "leaves" })) |text| {
        var names = std.mem.tokenizeAny(u8, text, " \t\r\n");
        while (names.next()) |name| try o.rows.append(try spring.maps.value(s.i, .{ .kind = "brew_leaf", .name = name, .usage = "unknown; filesystem access time is not reliable usage evidence" }));
    };
    try discover(s, s.i.base_state, 500000000, 10000, &o, Other.locks);
    if (o.partial > 0) {
        try s.problem("directory sizes", "directory sizes incomplete; bytes are lower bounds");
        s.errors.items[s.errors.items.len - 1].count = o.partial;
    }
    return o.rows.items;
}
