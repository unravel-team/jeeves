// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const store = @import("plugin_store.zig");
const m = @import("plugin_manifest.zig");
const Store = store.Store;
const Dir = std.Io.Dir;
pub const Request = struct { workspace: []const u8, prompt: []const u8, coordinator: []const u8, persona: []const u8 };
pub const Worker = struct { program: []const u8, executable: []const u8 };
pub const Grant = struct { api: u8, home: []const u8, id: []const u8, digest: []const u8, watch_tick: bool, worker_request: ?Request, worker: ?Worker = null };

pub fn overlaps(a: []const u8, b: []const u8) bool {
    return store.within(a, b) or store.within(b, a);
}
pub fn path(s: Store) ![]const u8 {
    return s.r.path(&.{ try s.r.realPath(s.r.env.get("HOME").?), ".local/state/jeeves/plugin-authority" });
}
pub fn private(s: Store, parent: Dir, name: []const u8, create: bool) !Dir {
    var d = try store.sub(s.r, parent, name, create);
    errdefer d.close(s.r.io);
    if ((try d.stat(s.r.io)).permissions.toMode() & 0o777 != 0o700) return error.AuthorityNotPrivate;
    if (create) try sync(s, parent);
    return d;
}
fn root(s: Store, create: bool) !Dir {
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
    return private(s, d, "plugin-authority", create);
}
pub fn directory(s: Store, id: []const u8, create: bool) !Dir {
    if (!m.name(id, true)) return error.InvalidPluginID;
    const home = s.home orelse return error.ExplicitHomeRequired;
    var base = try root(s, create);
    defer base.close(s.r.io);
    var selected = try private(s, base, &@import("skills.zig").hash(home), create);
    defer selected.close(s.r.io);
    return private(s, selected, id, create);
}
pub fn read(s: Store, rc: store.Receipt) !?Grant {
    if (!s.explicit or rc.digest == null) return null;
    var dir = directory(s, rc.id, false) catch |e| if (e == error.FileNotFound) return null else return e;
    defer dir.close(s.r.io);
    const g = (try readFile(s, dir, "grant.json", Grant)) orelse return null;
    if (g.api != 1 or !m.eq(g.home, s.home.?) or !m.eq(g.id, rc.id) or !m.eq(g.digest, rc.digest.?)) return null;
    return g;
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
// Caller holds the global registry lock for id. Never delete run history or pinned trees.
pub fn invalidate(s: Store, id: []const u8) !void {
    var base = root(s, false) catch |e| if (e == error.FileNotFound) return else return e;
    defer base.close(s.r.io);
    var it = base.iterate();
    while (try it.next(s.r.io)) |entry| {
        if (!store.digest(entry.name)) continue;
        var h = try private(s, base, entry.name, false);
        defer h.close(s.r.io);
        var d = private(s, h, id, false) catch |e| if (e == error.FileNotFound) continue else return e;
        defer d.close(s.r.io);
        d.deleteFile(s.r.io, "grant.json") catch |e| if (e == error.FileNotFound) continue else return e;
        try sync(s, d);
    }
}
