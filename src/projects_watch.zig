// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const Runtime = @import("runtime.zig").Runtime;
const reports = @import("reports.zig");
const state = @import("state.zig");
const List = std.array_list.Managed([]const u8);

pub const Owned = std.StringHashMap(void);

const CachedFile = struct {
    size: u64,
    mtime_ns: i96,
    inode: std.Io.File.INode,
    digest: [32]u8,
};

pub const StatCache = struct {
    a: std.mem.Allocator,
    entries: std.StringHashMap(CachedFile),

    pub fn init(a: std.mem.Allocator) StatCache {
        return .{ .a = a, .entries = .init(a) };
    }
    pub fn deinit(c: *StatCache) void {
        var it = c.entries.keyIterator();
        while (it.next()) |key| c.a.free(key.*);
        c.entries.deinit();
    }
    fn digestFor(c: *StatCache, r: *Runtime, absolute: []const u8, stat: std.Io.File.Stat) ![32]u8 {
        if (c.entries.get(absolute)) |cached| {
            if (cached.size == stat.size and cached.mtime_ns == stat.mtime.nanoseconds and cached.inode == stat.inode) {
                return cached.digest;
            }
        }
        const bytes = try r.readRequired(absolute);
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
        const entry = try c.entries.getOrPut(absolute);
        if (!entry.found_existing) entry.key_ptr.* = try c.a.dupe(u8, absolute);
        entry.value_ptr.* = .{ .size = stat.size, .mtime_ns = stat.mtime.nanoseconds, .inode = stat.inode, .digest = digest };
        return digest;
    }
};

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

fn walk(i: Instance, relative: []const u8, owned: Owned, cache: ?*StatCache, hash: *std.crypto.hash.sha2.Sha256, has_projects: *bool) !void {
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
    has_projects.* = true;
    var names = List.init(r.a);
    var it = dir.iterate();
    while (try it.next(r.io)) |entry| try names.append(try r.a.dupe(u8, entry.name));
    reports.sort(names.items);
    for (names.items) |name| {
        const rel = try std.mem.concat(r.a, u8, &.{ relative, "/", name });
        const absolute = try r.path(&.{ i.root, rel });
        const stat = std.Io.Dir.cwd().statFile(r.io, absolute, .{ .follow_symlinks = false }) catch |err| return r.failPath("lstat", absolute, err);
        if (stat.kind == .directory) {
            if (visible(try std.mem.concat(r.a, u8, &.{ rel, "/_" }), owned)) try walk(i, rel, owned, cache, hash, has_projects);
            continue;
        }
        if (!visible(rel, owned)) continue;
        if (stat.kind == .sym_link) return r.fail("report path must not be a symlink: {s}", .{absolute});
        const digest = if (cache) |c| try c.digestFor(r, absolute, stat) else blk: {
            const bytes = try r.readRequired(absolute);
            var d: [32]u8 = undefined;
            std.crypto.hash.sha2.Sha256.hash(bytes, &d, .{});
            break :blk d;
        };
        hash.update(try std.fmt.allocPrint(r.a, "{s}\x00{x}\n", .{ rel, &digest }));
    }
}

const Stamp = struct { hash: [32]u8, exists: bool };

fn stamp(i: Instance, owned: Owned, cache: ?*StatCache) !Stamp {
    _ = try reports.reportPath(i, &.{});
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    var has_projects = false;
    try walk(i, "projects", owned, cache, &hash, &has_projects);
    return .{ .hash = hash.finalResult(), .exists = has_projects };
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

const SeenRecord = struct {
    fingerprint: []const u8 = "",
    self_stamp: []const u8 = "",
};

fn readSeen(i: Instance) SeenRecord {
    const path = i.state("projects-watch-seen.json") catch return .{};
    const guard = i.r.guardDiagnostic();
    defer guard.deinit();
    const bytes = (i.r.read(path) catch return .{}) orelse return .{};
    return i.r.json(SeenRecord, bytes) catch .{};
}

fn writeSeen(i: Instance, record: SeenRecord) void {
    const path = i.state("projects-watch-seen.json") catch return;
    const guard = i.r.guardDiagnostic();
    defer guard.deinit();
    state.atomicJSON(i.r, path, record) catch {};
}

/// Called by `jeeves note` immediately after writing a report + index so the
/// manager's own note does not spuriously wake projects-watch / events.
/// Any subsequent operator edit changes the stamp and still wakes immediately.
pub fn recordSelfWrite(i: Instance) void {
    const guard = i.r.guardDiagnostic();
    defer guard.deinit();
    const owned = ownedProjects(i) catch return;
    const s = stamp(i, owned, null) catch return;
    const hex = std.fmt.bytesToHex(s.hash, .lower);
    var rec = readSeen(i);
    rec.self_stamp = &hex;
    writeSeen(i, rec);
}

fn emit(out: *std.Io.Writer, value: anytype) !void {
    try std.json.Stringify.value(value, .{}, out);
    try out.writeByte('\n');
    try out.flush();
}

/// Non-blocking incremental watcher usable both by standalone `projects-watch`
/// and by the unified `events --follow` stream without blocking event delivery.
pub const Watcher = struct {
    stabilize: f64,
    cache: StatCache,
    last: ?[32]u8 = null,
    pending: ?[32]u8 = null,
    pending_since: f64 = 0,
    seen: ?[64]u8 = null,

    pub fn init(a: std.mem.Allocator, stabilize: f64) Watcher {
        return .{ .stabilize = stabilize, .cache = .init(a) };
    }
    pub fn deinit(w: *Watcher) void {
        w.cache.deinit();
    }
    pub fn pollStep(w: *Watcher, i: Instance, out: *std.Io.Writer) !bool {
        const owned = try ownedProjects(i);
        const s = try stamp(i, owned, &w.cache);
        const current = s.hash;
        if (!s.exists) {
            w.last = current;
            w.pending = null;
            return false;
        }
        if (w.last) |v| if (std.mem.eql(u8, &v, &current)) {
            w.pending = null;
            return false;
        };
        const current_hex = std.fmt.bytesToHex(current, .lower);
        const persisted = readSeen(i);
        if (persisted.self_stamp.len == 64 and std.mem.eql(u8, persisted.self_stamp, &current_hex)) {
            w.last = current;
            w.pending = null;
            return false;
        }
        const now = i.r.now();
        if (w.pending == null or !std.mem.eql(u8, &w.pending.?, &current)) {
            w.pending = current;
            w.pending_since = now;
            if (w.stabilize > 0) return false;
        }
        if (now - w.pending_since < w.stabilize) return false;
        const changed = try changes(i, owned);
        var hash = std.crypto.hash.sha2.Sha256.init(.{});
        hash.update(&current);
        hash.update(try std.mem.join(i.r.a, "\n", changed));
        const fp_hex = std.fmt.bytesToHex(hash.finalResult(), .lower);
        const already_seen = (w.seen != null and std.mem.eql(u8, &w.seen.?, &fp_hex)) or
            (persisted.fingerprint.len == 64 and std.mem.eql(u8, persisted.fingerprint, &fp_hex));
        var emitted = false;
        if (changed.len > 0 and !already_seen) {
            try emit(out, .{ .enqueued_at = i.r.now(), .age_ms = 0, .changed = changed, .event = "projects-edit" });
            writeSeen(i, .{ .fingerprint = &fp_hex, .self_stamp = persisted.self_stamp });
            emitted = true;
        }
        w.last = current;
        w.pending = null;
        w.seen = fp_hex;
        return emitted;
    }
};

pub fn run(i: Instance, out: *std.Io.Writer, poll: f64, checks: usize) !void {
    const r = i.r;
    const held = state.lock(r, try i.state("projects-watch.lock"), false) catch |err| {
        if (err == error.Reported) return r.fail("another process holds {s}", .{try i.state("projects-watch.lock")});
        return err;
    };
    defer held.close(r.io);
    var cache = StatCache.init(std.heap.smp_allocator);
    defer cache.deinit();
    var last: ?[32]u8 = null;
    var seen: ?[64]u8 = null;
    var count: usize = 0;
    while (checks == 0 or count < checks) : (count += 1) {
        if (count > 0) try std.Io.sleep(r.io, .fromNanoseconds(@intFromFloat(poll * 1e9)), .awake);
        var arena = std.heap.ArenaAllocator.init(std.heap.smp_allocator);
        defer arena.deinit();
        var scoped: Runtime = .{ .a = arena.allocator(), .io = r.io, .env = r.env };
        var current = i;
        current.r = &scoped;
        check(current, out, poll, &cache, &last, &seen) catch |err| {
            if (err == error.Canceled or err == error.WriteFailed) return err;
            try emit(out, .{ .enqueued_at = r.now(), .age_ms = 0, .@"error" = scoped.takeDiagnostic(err), .event = "projects-watch-error" });
        };
    }
}

fn check(i: Instance, out: *std.Io.Writer, poll: f64, cache: *StatCache, last: *?[32]u8, seen: *?[64]u8) !void {
    const owned = try ownedProjects(i);
    const s = try stamp(i, owned, cache);
    const current = s.hash;
    if (last.*) |v| if (std.mem.eql(u8, &v, &current)) return;
    const current_hex = std.fmt.bytesToHex(current, .lower);
    const persisted = readSeen(i);
    if (persisted.self_stamp.len == 64 and std.mem.eql(u8, persisted.self_stamp, &current_hex)) {
        last.* = current;
        return;
    }
    try std.Io.sleep(i.r.io, .fromNanoseconds(@intFromFloat(poll * 1e9)), .awake);
    const stable = (try stamp(i, owned, cache)).hash;
    if (!std.mem.eql(u8, &current, &stable)) return;
    const changed = if (s.exists) try changes(i, owned) else &.{};
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    hash.update(&current);
    hash.update(try std.mem.join(i.r.a, "\n", changed));
    const fp_hex = std.fmt.bytesToHex(hash.finalResult(), .lower);
    const already_seen = (seen.* != null and std.mem.eql(u8, &seen.*.?, &fp_hex)) or
        (persisted.fingerprint.len == 64 and std.mem.eql(u8, persisted.fingerprint, &fp_hex));
    if (changed.len > 0 and !already_seen) {
        try emit(out, .{ .enqueued_at = i.r.now(), .age_ms = 0, .changed = changed, .event = "projects-edit" });
        writeSeen(i, .{ .fingerprint = &fp_hex, .self_stamp = persisted.self_stamp });
    }
    last.* = current;
    seen.* = fp_hex;
}
