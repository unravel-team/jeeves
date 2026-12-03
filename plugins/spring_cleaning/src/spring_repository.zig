// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const spring = @import("spring_clean.zig");
const Repository = struct { root: []const u8 = "", git: bool = false, jj: bool = false, unknown: bool = false };
fn repository(s: *spring.Scan, path: []const u8, cache: *std.StringHashMap(Repository)) !Repository {
    const resolved = std.Io.Dir.cwd().realPathFileAlloc(s.i.r.io, path, s.i.r.a) catch {
        try s.problem(path, "cannot resolve credential repository location");
        return .{ .unknown = true };
    };
    var dirs: std.array_list.Managed([]const u8) = .init(s.i.r.a);
    var dir = std.fs.path.dirname(resolved).?;
    var found: Repository = .{};
    while (true) {
        if (cache.get(dir)) |known| {
            found = known;
            break;
        }
        try dirs.append(dir);
        for ([_][]const u8{ ".git", ".jj" }) |marker| {
            const st = std.Io.Dir.cwd().statFile(s.i.r.io, try s.i.r.path(&.{ dir, marker }), .{}) catch |err| {
                if (err != error.FileNotFound) {
                    try s.problem(dir, "cannot inspect repository marker");
                    found.unknown = true;
                }
                continue;
            };
            if (st.kind == .directory or (std.mem.eql(u8, marker, ".git") and st.kind == .file)) {
                found.root = dir;
                if (std.mem.eql(u8, marker, ".git")) found.git = true else found.jj = true;
            }
        }
        if (found.root.len > 0 or found.unknown) break;
        const parent = std.fs.path.dirname(dir) orelse break;
        if (std.mem.eql(u8, parent, dir)) break;
        dir = parent;
    }
    for (dirs.items) |p| try cache.put(p, found);
    return found;
}
fn output(s: *spring.Scan, repo: []const u8, args: []const []const u8, ignore: bool) !?[]const u8 {
    return outputInput(s, repo, args, ignore, null);
}
fn outputInput(s: *spring.Scan, repo: []const u8, args: []const []const u8, ignore: bool, input: ?[]const u8) !?[]const u8 {
    if (s.expired()) {
        try s.problem(repo, "repository status time budget exhausted; status unknown");
        return null;
    }
    const result = spring.captureInput(s.i, args, repo, @min(s.deadline, spring.clock(s.i) + 2000000000), false, input) catch {
        try s.problem(repo, "repository status command failed, timed out or exceeded output limit; status unknown");
        return null;
    };
    if (result.term != .exited or (result.term.exited != 0 and !(ignore and result.term.exited == 1))) {
        try s.problem(repo, "repository status command failed, timed out or exceeded output limit; status unknown");
        return null;
    }
    return result.stdout;
}
const Status = struct { in: bool, status: []const u8 };
pub fn annotate(s: *spring.Scan) !void {
    var cache = std.StringHashMap(Repository).init(s.i.r.a);
    var statuses = std.StringHashMap(Status).init(s.i.r.a);
    var groups = std.StringHashMap(std.array_list.Managed([]const u8)).init(s.i.r.a);
    var repos = std.StringHashMap(Repository).init(s.i.r.a);
    var it = s.secrets.valueIterator();
    while (it.next()) |f| for (f.*.locations.items) |loc| {
        if (statuses.contains(loc.file)) continue;
        const repo = try repository(s, loc.file, &cache);
        try statuses.put(loc.file, .{ .in = repo.root.len > 0, .status = if (repo.unknown or repo.root.len > 0) "unknown" else "outside_repository" });
        if (repo.root.len > 0 and !repo.unknown) {
            const e = try groups.getOrPut(repo.root);
            if (!e.found_existing) e.value_ptr.* = .init(s.i.r.a);
            try e.value_ptr.append(loc.file);
            try repos.put(repo.root, repo);
        }
    };
    var gi = groups.iterator();
    while (gi.next()) |group| {
        const root = group.key_ptr.*;
        const repo = repos.get(root).?;
        const files = group.value_ptr.items;
        const has_jj = (try spring.program(s, "jj")).exists;
        const tracked = if (repo.jj and has_jj) try output(s, root, &.{ "jj", "--ignore-working-copy", "--at-op=@", "--no-pager", "--repository", root, "file", "list", "-T", "path ++ \"\\0\"" }, false) else try output(s, root, &.{ "git", "-c", "core.fsmonitor=false", "ls-files", "--cached", "-z" }, false);
        var args: std.array_list.Managed([]const u8) = .init(s.i.r.a);
        try args.appendSlice(&.{ "git", "-c", "core.fsmonitor=false" });
        var ignore_ready = true;
        if (!repo.git) {
            const store_ = try output(s, root, &.{ "jj", "--ignore-working-copy", "--at-op=@", "--no-pager", "--repository", root, "git", "root" }, false);
            const store = std.mem.trim(u8, store_ orelse "", " \t\r\n");
            ignore_ready = store_ != null and std.fs.path.isAbsolute(store);
            if (ignore_ready) try args.appendSlice(&.{ try std.mem.concat(s.i.r.a, u8, &.{ "--git-dir=", store }), try std.mem.concat(s.i.r.a, u8, &.{ "--work-tree=", root }) }) else if (store_ != null) try s.problem(root, "jj Git store location is unavailable; ignore status unknown");
        }
        try args.appendSlice(&.{ "check-ignore", "--no-index", "--stdin", "-z" });
        var input: std.Io.Writer.Allocating = .init(s.i.r.a);
        for (files) |file| {
            try input.writer.writeAll(file[root.len + 1 ..]);
            try input.writer.writeByte(0);
        }
        const ignored = if (ignore_ready) try outputInput(s, root, args.items, true, input.written()) else null;
        for (files) |file| {
            const relative = file[root.len + 1 ..];
            var status: []const u8 = "unknown";
            if (tracked) |text| {
                var found = false;
                var paths = std.mem.splitScalar(u8, text, 0);
                while (paths.next()) |p| {
                    if (std.mem.eql(u8, p, relative)) found = true;
                }
                if (found) status = "tracked" else if (ignored) |ignored_text| {
                    var ignored_found = false;
                    var paths_ = std.mem.splitScalar(u8, ignored_text, 0);
                    while (paths_.next()) |p| {
                        if (std.mem.eql(u8, p, relative)) ignored_found = true;
                    }
                    status = if (ignored_found) "ignored" else "untracked";
                }
            }
            try statuses.put(file, .{ .in = true, .status = status });
        }
    }
    it = s.secrets.valueIterator();
    while (it.next()) |f| for (f.*.locations.items) |*loc| {
        const status = statuses.get(loc.file).?;
        loc.in_repository = status.in;
        loc.repository_status = status.status;
        loc.repository_exposure = std.mem.eql(u8, status.status, "tracked") or std.mem.eql(u8, status.status, "untracked");
    };
}
