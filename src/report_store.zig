// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Str = []const u8;
const Instance = @import("instance.zig").Instance;
const eql = std.mem.eql;
const safe = @import("confined.zig");
const state = @import("util").files;
const Dir = std.Io.Dir;
const journal = "reports-recovery.json";
pub const mailbox = "operator-replies";
pub const Write = struct { path: Str, old: ?Str, bytes: Str };
const Change = struct { path: Str, old: ?Str, new: Str, stage: Str, mode: u32 };
pub fn sync(i: Instance, d: Dir) !void {
    try (std.Io.File{ .handle = d.handle, .flags = .{ .nonblocking = false } }).sync(i.r.io);
}
pub fn lock(i: Instance) !std.Io.File {
    const r = i.r;
    const held = try state.lock(r, try r.path(&.{ i.base_state, "reports.lock" }), true);
    errdefer held.close(r.io);
    recover(i) catch |err| return r.fail("repair: cannot finish the previous report update ({s}); inspect reports-recovery.json", .{@errorName(err)});
    return held;
}
pub fn hex(id: Str) bool {
    if (id.len != 64) return false;
    for (id) |ch| if (!std.ascii.isHex(ch) or std.ascii.isUpper(ch)) return false;
    return true;
}
fn parent(i: Instance, path: Str) !Dir {
    try safe.validate(path);
    const dir = std.fs.path.dirname(path) orelse return error.UnsafePath;
    const file = std.fs.path.basename(path);
    if (eql(u8, dir, mailbox)) {
        if (!std.mem.endsWith(u8, file, ".json") or !hex(file[0 .. file.len - 5])) return error.UnsafePath;
        return safe.directory(i.r, i.base_state, dir);
    }
    if (!eql(u8, path, "projects/INDEX.md")) {
        if (!std.mem.startsWith(u8, dir, "projects/") or (!eql(u8, file, "progress.md") and !eql(u8, file, "decisions.md"))) return error.UnsafePath;
        try @import("reports.zig").validFolder(i.r, dir[9..]);
    }
    return safe.directory(i.r, i.root, dir);
}
fn hashAt(i: Instance, d: Dir, name: Str) !?Str {
    var temp = i.r.*;
    var arena = std.heap.ArenaAllocator.init(std.heap.smp_allocator);
    defer arena.deinit();
    temp.a = arena.allocator();
    const bytes = safe.readAt(&temp, d, name) catch |err| if (err == error.FileNotFound) return null else return err;
    return try safe.digest(i.r, bytes);
}
fn same(a: ?Str, b: ?Str) bool {
    if (a) |x| return eql(u8, x, b orelse return false);
    return b == null;
}
fn stage(i: Instance, w: Write) !Change {
    const r = i.r;
    if (w.bytes.len > safe.limit) return r.fail("invalid: report exceeds 16 MiB", .{});
    var d = try parent(i, w.path);
    defer d.close(r.io);
    const file = std.fs.path.basename(w.path);
    if (!same(try hashAt(i, d, file), w.old)) return r.fail("stale: file changed while preparing report", .{});
    const mode = if (w.old != null) (try d.statFile(r.io, file, .{ .follow_symlinks = false })).permissions.toMode() & 0o777 else 0o600;
    if (mode & 0o200 == 0) return r.fail("unavailable: report is read-only", .{});
    var nonce: [16]u8 = undefined;
    try r.io.randomSecure(&nonce);
    const temp = try std.fmt.allocPrint(r.a, ".jeeves-{x}", .{&nonce});
    const f = try d.createFile(r.io, temp, .{ .exclusive = true, .permissions = .fromMode(0o600) });
    defer f.close(r.io);
    errdefer d.deleteFile(r.io, temp) catch {};
    try f.writeStreamingAll(r.io, w.bytes);
    try f.sync(r.io);
    try sync(i, d);
    return .{ .path = w.path, .old = w.old, .new = try safe.digest(r, w.bytes), .stage = temp, .mode = mode };
}
pub fn commit(i: Instance, writes: []const Write) !void {
    const r = i.r;
    var pending: std.array_list.Managed(Change) = .init(r.a);
    var publishing = false;
    errdefer if (!publishing) {
        for (pending.items) |change| {
            var d = parent(i, change.path) catch continue;
            defer d.close(r.io);
            d.deleteFile(r.io, change.stage) catch {};
        }
    };
    for (writes) |w| {
        if (same(w.old, try safe.digest(r, w.bytes))) continue;
        try pending.append(try stage(i, w));
    }
    if (pending.items.len == 0) return;
    const bytes = try std.json.Stringify.valueAlloc(r.a, pending.items, .{});
    publishing = true;
    try state.atomicBytes(r, try r.path(&.{ i.base_state, journal }), bytes);
    recover(i) catch |err| return r.fail("repair: report update incomplete ({s}); inspect before retrying", .{@errorName(err)});
}
// Check the whole transaction before publishing anything, then recheck each
// destination immediately before rename. External editors do not hold our lock.
fn check(i: Instance, d: Dir, c: Change) !bool {
    if (!std.mem.startsWith(u8, c.stage, ".jeeves-") or std.mem.indexOfScalar(u8, c.stage, '/') != null or c.mode > 0o777) return error.InvalidJournal;
    const current = try hashAt(i, d, std.fs.path.basename(c.path));
    if (same(current, c.new)) return false;
    if (!same(current, c.old) or !same(try hashAt(i, d, c.stage), c.new)) return error.Edited;
    return true;
}
fn recover(i: Instance) !void {
    const r = i.r;
    const bytes = safe.read(r, i.base_state, journal) catch |err| if (err == error.FileNotFound) return else return err;
    const changes = try std.json.parseFromSliceLeaky([]Change, r.a, bytes, .{});
    if (changes.len == 0 or changes.len > 3) return error.InvalidJournal;
    for ([_]bool{ false, true }) |publish| {
        for (changes) |c| {
            var d = try parent(i, c.path);
            defer d.close(r.io);
            const replace = try check(i, d, c);
            if (!publish) continue;
            const file = std.fs.path.basename(c.path);
            if (replace) try d.rename(c.stage, d, file, r.io);
            if (!same(try hashAt(i, d, file), c.new)) return error.Edited;
            const f = try d.openFile(r.io, file, .{ .follow_symlinks = false, .allow_directory = false });
            defer f.close(r.io);
            try f.setPermissions(r.io, .fromMode(@intCast(c.mode)));
            try f.sync(r.io);
            try sync(i, d);
        }
    }
    var root = try safe.directory(r, i.base_state, "");
    defer root.close(r.io);
    try root.deleteFile(r.io, journal);
    try sync(i, root);
}
pub fn create(i: Instance, root: Str, dir: Str, name: Str) !void {
    var d = try safe.directory(i.r, root, dir);
    defer d.close(i.r.io);
    d.createDir(i.r.io, name, .fromMode(0o700)) catch |err| if (err != error.PathAlreadyExists) return err;
    var child = try d.openDir(i.r.io, name, .{ .follow_symlinks = false });
    defer child.close(i.r.io);
    if ((try child.stat(i.r.io)).permissions.toMode() & 0o077 != 0) return error.NotPrivate;
    try sync(i, d);
}
