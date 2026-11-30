// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const Runtime = @import("runtime.zig").Runtime;
const reports = @import("reports.zig");
const state = @import("state.zig");
const List = std.array_list.Managed([]const u8);
pub const Owned = std.StringHashMap(void);
pub fn ownedProjects(i: Instance) !Owned {
    const r = i.r;
    var owned = Owned.init(r.a);
    const path = try r.path(&.{ i.base_state, "deputies" });
    var dir = std.Io.Dir.cwd().openDir(r.io, path, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => null,
        else => return r.failPath("open", path, err),
    };
    if (dir) |*d| {
        defer d.close(r.io);
        var it = d.iterate();
        while (try it.next(r.io)) |entry| {
            const bytes = (try r.read(try r.path(&.{ path, entry.name, "projects.json" }))) orelse continue;
            const v = try r.json(struct { projects: [][]const u8 = &.{} }, bytes);
            for (v.projects) |p| {
                try reports.validFolder(r, p);
                try owned.put(p, {});
            }
        }
    }
    if (i.deputy.len != 0) {
        owned.clearRetainingCapacity();
        try owned.put("\x00include", {});
        if (try r.read(try i.state("projects.json"))) |bytes| {
            const v = try r.json(struct { projects: [][]const u8 = &.{} }, bytes);
            for (v.projects) |p| try owned.put(p, {});
        }
    }
    return owned;
}
fn visible(path: []const u8, owned: Owned) bool {
    var parts = std.mem.splitScalar(u8, path, '/');
    if (!std.mem.eql(u8, parts.next() orelse "", "projects")) return false;
    const folder = parts.next() orelse return false;
    if (owned.contains("\x00include")) {
        if (!owned.contains(folder)) return false;
    } else if (owned.contains(folder)) return false;
    var prior = parts.next();
    while (parts.next()) |part| {
        if (std.mem.eql(u8, prior orelse "", "research")) return false;
        prior = part;
    }
    return true;
}
fn walk(i: Instance, relative: []const u8, owned: Owned, hash: *std.crypto.hash.sha2.Sha256) !void {
    const r = i.r;
    const path = try r.path(&.{ i.root, relative });
    var dir = std.Io.Dir.cwd().openDir(r.io, path, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => {
            if (std.mem.eql(u8, relative, "projects")) return;
            return r.failPath("open", path, err);
        },
        else => return r.failPath("open", path, err),
    };
    defer dir.close(r.io);
    var names = List.init(r.a);
    var it = dir.iterate();
    while (try it.next(r.io)) |entry| try names.append(try r.a.dupe(u8, entry.name));
    reports.sort(names.items);
    for (names.items) |name| {
        const rel = try std.mem.concat(r.a, u8, &.{ relative, "/", name });
        const absolute = try r.path(&.{ i.root, rel });
        const stat = std.Io.Dir.cwd().statFile(r.io, absolute, .{ .follow_symlinks = false }) catch |err| return r.failPath("lstat", absolute, err);
        if (stat.kind == .directory) {
            if (visible(try std.mem.concat(r.a, u8, &.{ rel, "/_" }), owned)) try walk(i, rel, owned, hash);
            continue;
        }
        if (!visible(rel, owned)) continue;
        if (stat.kind == .sym_link) return r.fail("report path must not be a symlink: {s}", .{absolute});
        const bytes = try r.readRequired(absolute);
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
        hash.update(try std.fmt.allocPrint(r.a, "{s}\x00{x}\n", .{ rel, &digest }));
    }
}
fn stamp(i: Instance, owned: Owned) ![32]u8 {
    _ = try reports.reportPath(i, &.{});
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    try walk(i, "projects", owned, &hash);
    return hash.finalResult();
}
fn changes(i: Instance, owned: Owned) ![][]const u8 {
    const r = i.r;
    var changed = List.init(r.a);
    if (!try @import("vcs.zig").useJJ(i, i.root)) {
        const out = try i.command(i.config.tools.git, &.{ "--no-optional-locks", "-c", "core.fsmonitor=false", "-C", i.root, "status", "--porcelain=v1", "-z", "--untracked-files=all", "--", "projects" });
        var records = std.mem.splitScalar(u8, out, 0);
        while (records.next()) |line| {
            if (line.len < 4) continue;
            const status = line[0..2];
            if (visible(line[3..], owned)) try changed.append(try std.fmt.allocPrint(r.a, "{s} {s}", .{ std.mem.trim(u8, status, " \t\r\n"), line[3..] }));
            if (std.mem.indexOfAny(u8, status, "RC") != null) _ = records.next();
        }
    } else {
        const out = try i.command(i.config.tools.jj, &.{ "--no-pager", "diff", "--summary", "projects" });
        var lines = std.mem.splitScalar(u8, std.mem.trim(u8, out, " \t\r\n"), '\n');
        while (lines.next()) |line| {
            const at = std.mem.indexOfScalar(u8, line, ' ') orelse continue;
            var path = line[at + 1 ..];
            if (std.mem.indexOfScalar(u8, path, '{')) |open| if (std.mem.indexOfScalar(u8, path[open..], '}')) |close_| {
                const close = open + close_;
                if (std.mem.indexOf(u8, path[open..close], " => ")) |arrow| path = try std.mem.concat(r.a, u8, &.{ path[0..open], path[open + arrow + 4 .. close], path[close + 1 ..] });
            };
            if (visible(path, owned)) try changed.append(try std.fmt.allocPrint(r.a, "{s} {s}", .{ line[0..at], path }));
        }
    }
    reports.sort(changed.items);
    return changed.items;
}
fn emit(out: *std.Io.Writer, value: anytype) !void {
    try std.json.Stringify.value(value, .{}, out);
    try out.writeByte('\n');
    try out.flush();
}
pub fn run(i: Instance, out: *std.Io.Writer, poll: f64, checks: usize) !void {
    const r = i.r;
    const held = state.lock(r, try i.state("projects-watch.lock"), false) catch |err| {
        if (err == error.Reported) return r.fail("another process holds {s}", .{try i.state("projects-watch.lock")});
        return err;
    };
    defer held.close(r.io);
    var last: ?[32]u8 = null;
    var seen: ?[32]u8 = null;
    var count: usize = 0;
    while (checks == 0 or count < checks) : (count += 1) {
        if (count > 0) try std.Io.sleep(r.io, .fromNanoseconds(@intFromFloat(poll * 1e9)), .awake);
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        var scoped: Runtime = .{ .a = arena.allocator(), .io = r.io, .env = r.env };
        var current = i;
        current.r = &scoped;
        check(current, out, poll, &last, &seen) catch |err| {
            if (err == error.Canceled or err == error.WriteFailed) return err;
            try emit(out, .{ .@"error" = scoped.diagnostic orelse @import("errors.zig").reason(err), .event = "projects-watch-error" });
        };
    }
}
fn check(i: Instance, out: *std.Io.Writer, poll: f64, last: *?[32]u8, seen: *?[32]u8) !void {
    const owned = try ownedProjects(i);
    const current = try stamp(i, owned);
    if (last.*) |v| if (std.mem.eql(u8, &v, &current)) return;
    try std.Io.sleep(i.r.io, .fromNanoseconds(@intFromFloat(poll * 1e9)), .awake);
    const stable = try stamp(i, owned);
    if (!std.mem.eql(u8, &current, &stable)) return;
    const changed = try changes(i, owned);
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    hash.update(&current);
    hash.update(try std.mem.join(i.r.a, "\n", changed));
    const fingerprint = hash.finalResult();
    if (changed.len > 0 and (seen.* == null or !std.mem.eql(u8, &seen.*.?, &fingerprint))) try emit(out, .{ .changed = changed, .event = "projects-edit" });
    last.* = current;
    seen.* = fingerprint;
}
