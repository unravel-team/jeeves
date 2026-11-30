// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const spring = @import("spring_clean.zig");
pub fn excluded(name: []const u8) bool {
    for ([_][]const u8{ ".git", ".jj", "node_modules", ".venv" }) |n| {
        if (std.mem.eql(u8, name, n)) return true;
    }
    return false;
}
pub fn ordinary(s: *spring.Scan, path: []const u8, context: anytype, comptime visit: anytype) anyerror!void {
    if (s.expired()) return;
    const st = std.Io.Dir.cwd().statFile(s.i.r.io, path, .{ .follow_symlinks = false }) catch |err| {
        if (err != error.FileNotFound) try s.problem(path, "unreadable path");
        return;
    };
    try visit(context, spring.Entry{ .path = path, .name = std.fs.path.basename(path), .stat = st });
    if (st.kind != .directory or excluded(std.fs.path.basename(path))) return;
    const entries = spring.vcs.directories(s.i, path) catch {
        try s.problem(path, "unreadable path");
        return;
    };
    for (entries) |name| try ordinary(s, try s.i.r.path(&.{ path, name }), context, visit);
}
pub fn agents(s: *spring.Scan, roots: []const []const u8, context: anytype, comptime visit: anytype) !void {
    var seen = std.StringHashMap(void).init(s.i.r.a);
    for (roots) |root| {
        _ = std.Io.Dir.cwd().statFile(s.i.r.io, root, .{ .follow_symlinks = false }) catch |err| {
            if (err == error.FileNotFound) continue;
            try s.problem(root, "cannot inspect agent source");
            continue;
        };
        try agent(s, root, std.fs.path.basename(root), true, &seen, context, visit);
    }
}
fn agent(s: *spring.Scan, path: []const u8, name: []const u8, resolve: bool, seen: *std.StringHashMap(void), context: anytype, comptime visit: anytype) anyerror!void {
    if (s.expired()) return;
    const target = if (resolve) std.Io.Dir.cwd().realPathFileAlloc(s.i.r.io, path, s.i.r.a) catch {
        try s.problem(path, "cannot resolve agent source");
        return;
    } else path;
    const st = std.Io.Dir.cwd().statFile(s.i.r.io, target, .{}) catch {
        try s.problem(path, "cannot inspect agent source");
        return;
    };
    if (st.kind == .directory) {
        const home = std.Io.Dir.cwd().realPathFileAlloc(s.i.r.io, s.home, s.i.r.a) catch s.home;
        if (std.mem.eql(u8, target, home) or std.mem.eql(u8, target, "/")) {
            try s.problem(path, "agent directory resolves to HOME or filesystem root; skipped");
            return;
        }
        if (excluded(name) or excluded(std.fs.path.basename(target))) return;
    }
    try visit(context, spring.Entry{ .path = target, .name = name, .stat = st });
    if (st.kind != .directory or seen.contains(target)) return;
    try seen.put(target, {});
    const entries = spring.vcs.directories(s.i, target) catch {
        try s.problem(target, "cannot read agent directory");
        return;
    };
    for (entries) |entry| {
        const child = try s.i.r.path(&.{ target, entry });
        const info = std.Io.Dir.cwd().statFile(s.i.r.io, child, .{ .follow_symlinks = false }) catch {
            try s.problem(child, "cannot inspect agent source");
            continue;
        };
        try agent(s, child, entry, info.kind == .sym_link, seen, context, visit);
    }
}
pub const Stats = struct { entries: usize = 0, complete: bool = true, limit: []const u8 = "" };
pub fn bounded(s: *spring.Scan, root: []const u8, budget: i128, limit: usize, context: anytype, comptime visit: anytype) !Stats {
    var stats: Stats = .{};
    const deadline = @min(s.deadline, spring.clock(s.i) + budget);
    const st = std.Io.Dir.cwd().statFile(s.i.r.io, root, .{}) catch |err| {
        if (err != error.FileNotFound) {
            try s.problem(root, "cannot inspect directory root");
            return .{ .complete = false, .limit = "unreadable_path" };
        }
        return stats;
    };
    if (st.kind == .directory) {
        const target = std.Io.Dir.cwd().realPathFileAlloc(s.i.r.io, root, s.i.r.a) catch root;
        const home = std.Io.Dir.cwd().realPathFileAlloc(s.i.r.io, s.home, s.i.r.a) catch s.home;
        if (std.mem.eql(u8, target, home) or std.mem.eql(u8, target, "/")) {
            try s.problem(root, "directory root resolves to HOME or filesystem root; skipped");
            return .{ .complete = false, .limit = "scope_refused" };
        }
    }
    stats.entries = 1;
    if (!try visit(context, spring.Entry{ .path = root, .name = std.fs.path.basename(root), .stat = st }) or st.kind != .directory) return stats;
    var dirs: std.array_list.Managed([]const u8) = .init(s.i.r.a);
    try dirs.append(root);
    while (dirs.pop()) |path| {
        var dir = std.Io.Dir.cwd().openDir(s.i.r.io, path, .{ .iterate = true }) catch {
            try s.problem(path, "cannot read directory");
            stats.complete = false;
            stats.limit = "unreadable_path";
            continue;
        };
        defer dir.close(s.i.r.io);
        var it = dir.iterate();
        while (true) {
            if (spring.clock(s.i) >= deadline) return .{ .entries = stats.entries, .complete = false, .limit = "time_budget" };
            const entry = it.next(s.i.r.io) catch {
                try s.problem(path, "cannot list directory");
                stats.complete = false;
                stats.limit = "unreadable_path";
                break;
            };
            const e = entry orelse break;
            if (stats.entries >= limit) return .{ .entries = stats.entries, .complete = false, .limit = "entry_limit" };
            const child = try s.i.r.path(&.{ path, e.name });
            const info = std.Io.Dir.cwd().statFile(s.i.r.io, child, .{ .follow_symlinks = false }) catch {
                try s.problem(child, "cannot stat size entry");
                stats.complete = false;
                stats.limit = "unreadable_path";
                continue;
            };
            stats.entries += 1;
            if (try visit(context, spring.Entry{ .path = child, .name = e.name, .stat = info }) and info.kind == .directory) try dirs.append(child);
        }
    }
    return stats;
}
