// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const store = @import("plugin_store.zig");
const m = @import("plugin_manifest.zig");
const Store = store.Store;
const Dir = std.Io.Dir;
pub fn overlaps(a: []const u8, b: []const u8) bool {
    return store.within(a, b) or store.within(b, a);
}
pub fn path(s: Store) ![]const u8 {
    return s.r.path(&.{ try s.r.realPath(s.r.env.get("HOME").?), ".local/state/jeeves/instances" });
}
pub fn private(s: Store, parent: Dir, name: []const u8, create: bool) !Dir {
    var d = try store.sub(s.r, parent, name, create);
    errdefer d.close(s.r.io);
    if ((try d.stat(s.r.io)).permissions.toMode() & 0o777 != 0o700) return error.AuthorityNotPrivate;
    if (create) try sync(s, parent);
    return d;
}
pub fn root(s: Store, create: bool) !Dir {
    const p = try path(s);
    for ([_]?[]const u8{ s.home, s.project }) |selection| if (selection) |dir| {
        if (overlaps(p, dir)) return error.PluginAuthorityOverlapsProject;
    };
    var d = try Dir.cwd().openDir(s.r.io, try s.r.realPath(s.r.env.get("HOME").?), .{});
    defer d.close(s.r.io);
    for ([_][]const u8{ ".local", "state", "jeeves" }) |part| {
        const next = try store.sub(s.r, d, part, create);
        if (create) try sync(s, d);
        d.close(s.r.io);
        d = next;
    }
    return private(s, d, "instances", create);
}
pub fn directory(s: Store, id: []const u8, create: bool) !Dir {
    if (!m.name(id, true)) return error.InvalidPluginID;
    const home = s.home orelse return error.ExplicitHomeRequired;
    var base = try root(s, create);
    defer base.close(s.r.io);
    var selected = try private(s, base, &@import("skills.zig").hash(home), create);
    defer selected.close(s.r.io);
    var jobs = try private(s, selected, "plugin-jobs", create);
    defer jobs.close(s.r.io);
    return private(s, jobs, id, create);
}
pub fn enabled(s: Store, rc: store.Receipt) !bool {
    if (!s.explicit or !rc.active or rc.generation == null) return false;
    var dir = directory(s, rc.id, false) catch |e| if (e == error.FileNotFound) return false else return e;
    defer dir.close(s.r.io);
    const token = (try readFile(s, dir, "enabled.json", []const u8)) orelse return false;
    return m.eq(token, rc.generation.?);
}
/// Caller holds the registry lock. Reinstallation of identical bytes is still a new selection.
pub fn checkSelection(s: Store, rc: store.Receipt, scheduled: bool) !void {
    const active = try s.active(rc.id);
    if (!m.eq(active.generation orelse return error.PackageChanged, rc.generation.?) or !m.eq(active.digest.?, rc.digest.?)) return error.PackageChanged;
    if (scheduled and !try enabled(s, active)) return error.PluginDisabled;
}
pub fn readFile(s: Store, dir: Dir, name: []const u8, comptime T: type) !?T {
    const f = m.file(s.r, dir, name) catch |e| if (e == error.FileNotFound) return null else return e;
    defer f.close(s.r.io);
    var st: std.c.Stat = undefined;
    if (std.c.fstat(f.handle, &st) != 0 or st.uid != std.c.getuid() or (try f.stat(s.r.io)).permissions.toMode() & 0o777 != 0o600) return error.UnsafeAuthorityFile;
    var buf: [4096]u8 = undefined;
    var reader = f.reader(s.r.io, &buf);
    const bytes = try reader.interface.allocRemaining(s.r.a, .limited(m.limit));
    return try std.json.parseFromSliceLeaky(T, s.r.a, bytes, .{ .allocate = .alloc_always });
}
pub fn sync(s: Store, d: Dir) !void {
    try (std.Io.File{ .handle = d.handle, .flags = .{ .nonblocking = false } }).sync(s.r.io);
}
pub fn write(s: Store, d: Dir, name: []const u8, value: anytype) !void {
    var a = try d.createFileAtomic(s.r.io, name, .{ .replace = true, .permissions = .fromMode(0o600) });
    defer a.deinit(s.r.io);
    try a.file.writeStreamingAll(s.r.io, try std.json.Stringify.valueAlloc(s.r.a, value, .{}));
    try a.file.sync(s.r.io);
    try a.replace(s.r.io);
    try sync(s, d);
}
