// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const R = @import("runtime.zig").Runtime;
const m = @import("plugin_manifest.zig");
const Dir = std.Io.Dir;
const eq = m.eq;
pub fn directoryFile(d: Dir) std.Io.File {
    return .{ .handle = d.handle, .flags = .{ .nonblocking = false } };
}
pub const Scope = @import("plugin_scope.zig").Scope;
pub const Receipt = struct {
    api: u8 = 1,
    operation: enum { install, upgrade, link, remove },
    id: []const u8,
    version: []const u8,
    source: []const u8,
    commit: ?[]const u8 = null,
    tracking_ref: ?[]const u8 = null,
    root: []const u8,
    digest: ?[]const u8 = null,
    previous_digest: ?[]const u8 = null,
    generation: ?[]const u8 = null,
    active: bool = true,
    marketplace: ?[]const u8 = null,
    catalog_defaults: ?m.Defaults = null,
    catalog_origin: ?[]const u8 = null,
    catalog_revision: ?[]const u8 = null,
    subdir: []const u8 = "",
    unsupported: []const []const u8 = &.{},
    scope: Scope = .user,
    session_scope: ?Scope = null,
    session_enabled: bool = true,
};
pub fn within(child: []const u8, parent: []const u8) bool {
    return @import("vcs.zig").contained(parent, child);
}
fn checked(r: *R, d: Dir) !void {
    var st: std.c.Stat = undefined;
    if (std.c.fstat(d.handle, &st) != 0 or st.uid != std.c.getuid() or (try d.stat(r.io)).permissions.toMode() & 0o022 != 0) return r.fail("registry directory must be user-owned and not writable by others", .{});
}
pub fn sub(r: *R, d: Dir, part: []const u8, create: bool) !Dir {
    if (create) d.createDir(r.io, part, .fromMode(0o700)) catch |e| if (e != error.PathAlreadyExists) return e;
    var child = try d.openDir(r.io, part, .{ .iterate = true, .follow_symlinks = false });
    errdefer child.close(r.io);
    try checked(r, child);
    return child;
}
pub const Store = struct {
    r: *R,
    root: []const u8,
    dir: Dir,
    receipts: Dir,
    global: Dir,
    scope: Scope = .user,
    project: ?[]const u8,
    home: ?[]const u8,
    explicit: bool,
    pub fn open(r: *R, home: ?[]const u8, create: bool) !Store {
        const login = r.env.get("HOME") orelse return r.fail("plugin registry requires HOME", .{});
        if (!std.fs.path.isAbsolute(login)) return r.fail("plugin registry requires absolute HOME", .{});
        const base = try r.realPath(login);
        const root = try r.path(&.{ base, ".local/share/jeeves/plugins" });
        var project: ?[]const u8 = null;
        var selected: ?[]const u8 = null;
        if (home orelse r.env.get("JEEVES_HOME")) |selection| {
            const i = try @import("instance.zig").resolve(r, selection);
            selected = try r.realPath(i.root);
            if (within(root, i.root) or within(i.root, root)) return r.fail("registry overlaps selected home", .{});
            if (i.config.repositories.root.len != 0) {
                const repo = try @import("instance.zig").canonicalFuture(r, try @import("instance.zig").resolvePath(r, i.root, i.config.repositories.root));
                project = repo;
                if (within(root, repo) or within(repo, root)) return r.fail("registry overlaps selected repository", .{});
            }
        }
        var dir = try Dir.cwd().openDir(r.io, base, .{});
        errdefer dir.close(r.io);
        for ([_][]const u8{ ".local", "share", "jeeves", "plugins" }) |part| {
            const next = try sub(r, dir, part, create);
            dir.close(r.io);
            dir = next;
        }
        const global = try sub(r, dir, ".receipts", create);
        return .{ .global = global, .r = r, .root = root, .home = selected, .explicit = home != null, .project = project, .dir = dir, .receipts = global };
    }
    pub fn close(s: *Store) void {
        if (s.scope != .user) s.receipts.close(s.r.io);
        s.global.close(s.r.io);
        s.dir.close(s.r.io);
    }
    pub fn select(s: *Store, scope: Scope, create: bool) !void {
        const dir = if (scope == .user) s.global else try sub(s.r, s.global, try @import("plugin_scope.zig").key(s.r, scope), create);
        if (s.scope != .user) s.receipts.close(s.r.io);
        s.scope = scope;
        s.receipts = dir;
    }
    pub fn effective(s: *Store, id: []const u8) !Receipt {
        return s.atOrBelow(id, .local);
    }
    pub fn atOrBelow(s: *Store, id: []const u8, top: Scope) !Receipt {
        var override: ?bool = null;
        var layer: ?Scope = null;
        for (@import("plugin_scope.zig").precedence) |scope| {
            if (@backingInt(scope) > @backingInt(top)) continue;
            s.select(scope, false) catch |err| if (err == error.FileNotFound) continue else return err;
            if (override == null) {
                override = try s.mask(id);
                if (override != null) layer = scope;
            }
            if (try s.get(id)) |found| if (found.active) {
                var rc = found;
                rc.session_scope = layer;
                rc.session_enabled = override orelse rc.session_enabled;
                return rc;
            };
        }
        return s.r.fail("plugin {s} is not active", .{id});
    }
    pub fn mask(s: Store, id: []const u8) !?bool {
        const file = try s.key(id, ".mask");
        const f = m.file(s.r, s.receipts, file) catch |err| if (err == error.FileNotFound) return null else return err;
        defer f.close(s.r.io);
        var buf: [8]u8 = undefined;
        var reader = f.reader(s.r.io, &buf);
        const bytes = try reader.interface.allocRemaining(s.r.a, .limited(8));
        if (eq(bytes, "true")) return true;
        if (eq(bytes, "false")) return false;
        return error.InvalidSessionMask;
    }
    pub fn setMask(s: Store, id: []const u8, value: ?bool) !void {
        const k = try s.key(id, ".mask");
        if (value) |enabled| {
            var file = try s.receipts.createFileAtomic(s.r.io, k, .{ .replace = true, .permissions = .fromMode(0o600) });
            defer file.deinit(s.r.io);
            try file.file.writeStreamingAll(s.r.io, if (enabled) "true" else "false");
            try file.replace(s.r.io);
        } else s.receipts.deleteFile(s.r.io, k) catch |err| if (err != error.FileNotFound) return err;
    }
    pub fn anotherSelection(s: Store, id: []const u8) !bool {
        var copy = s;
        if (s.scope != .user) {
            copy.receipts = s.global;
            if (try copy.get(id)) |rc| if (rc.active) return true;
        }
        var it = s.global.iterate();
        while (try it.next(s.r.io)) |item| {
            if (!std.mem.startsWith(u8, item.name, ".local-") and !std.mem.startsWith(u8, item.name, ".project-")) continue;
            if (s.scope != .user and eq(item.name, try @import("plugin_scope.zig").key(s.r, s.scope))) continue;
            copy.receipts = try sub(s.r, s.global, item.name, false);
            defer copy.receipts.close(s.r.io);
            if (try copy.get(id)) |rc| if (rc.active) return true;
        }
        return false;
    }
    fn key(s: Store, id: []const u8, suffix: []const u8) ![]const u8 {
        if (!m.name(id, true)) return s.r.usage("invalid plugin ID", .{});
        return std.mem.concat(s.r.a, u8, &.{ id, suffix });
    }
    pub fn lock(s: Store, id: []const u8) !std.Io.File {
        const k = try s.key(id, ".lock");
        return s.global.createFile(s.r.io, k, .{ .exclusive = true, .lock = .exclusive, .permissions = .fromMode(0o600) }) catch |e| switch (e) {
            error.PathAlreadyExists => s.global.openFile(s.r.io, k, .{ .follow_symlinks = false, .mode = .read_write, .lock = .exclusive, .allow_directory = false }),
            else => e,
        };
    }
    pub fn get(s: Store, id: []const u8) !?Receipt {
        const k = try s.key(id, ".json");
        const st = s.receipts.statFile(s.r.io, k, .{ .follow_symlinks = false }) catch |e| switch (e) {
            error.FileNotFound => return null,
            else => return e,
        };
        if (st.kind != .file or st.permissions.toMode() & 0o077 != 0) return error.UnsafeReceipt;
        const object = try std.json.parseFromSliceLeaky(m.V, s.r.a, try m.text(s.r, s.receipts, k), .{});
        if (object != .object) return error.InvalidReceipt;
        inline for (.{ "operation", "id", "version", "source", "root" }) |field| if ((object.object.get(field) orelse return error.InvalidReceipt) != .string) return error.InvalidReceipt;
        inline for (.{ "digest", "previous_digest", "generation" }) |field| {
            const val = object.object.get(field) orelse return error.InvalidReceipt;
            if (val != .null and (val != .string or !digest(val.string))) return error.InvalidReceipt;
        }
        if ((object.object.get("api") orelse return error.InvalidReceipt) != .integer or (object.object.get("active") orelse return error.InvalidReceipt) != .bool) return error.InvalidReceipt;
        const rc = try std.json.parseFromValueLeaky(Receipt, s.r.a, object, .{});
        if ((rc.generation == null) != (rc.digest == null)) return error.InvalidReceipt;
        if ((rc.operation == .upgrade) != (rc.previous_digest != null) or (rc.operation == .link and rc.digest != null)) return error.InvalidReceipt;
        if (rc.api != 1 or !eq(rc.id, id) or !m.version(rc.version) or !std.fs.path.isAbsolute(rc.root) or rc.active == (rc.operation == .remove)) return error.InvalidReceipt;
        if (rc.digest) |dig| {
            if (!digest(dig) or !eq(rc.root, try s.r.path(&.{ s.root, id, dig }))) return error.InvalidReceipt;
        } else if (!eq(rc.root, rc.source) or !(rc.operation == .link or rc.operation == .remove)) return error.InvalidReceipt;
        return rc;
    }
    pub fn active(s: Store, id: []const u8) !Receipt {
        if (try s.get(id)) |rc| if (rc.active) return rc;
        return s.r.fail("plugin {s} is not active", .{id});
    }
    pub fn save(s: Store, rc: Receipt) !void {
        var a = try s.receipts.createFileAtomic(s.r.io, try s.key(rc.id, ".json"), .{ .replace = true, .permissions = .fromMode(0o600) });
        defer a.deinit(s.r.io);
        try a.file.writeStreamingAll(s.r.io, try std.json.Stringify.valueAlloc(s.r.a, rc, .{}));
        try a.file.sync(s.r.io);
        try a.replace(s.r.io);
    }
    pub fn tree(s: Store, rc: Receipt) !Dir {
        if (rc.digest) |dig| {
            var parent = try sub(s.r, s.dir, rc.id, false);
            defer parent.close(s.r.io);
            var d = try sub(s.r, parent, dig, false);
            errdefer d.close(s.r.io);
            try directoryFile(d).lock(s.r.io, .shared);
            return d;
        }
        if (!eq(try s.r.realPath(rc.root), rc.root)) return error.DevelopmentLinkMoved;
        return Dir.cwd().openDir(s.r.io, rc.root, .{ .follow_symlinks = false });
    }
};
pub fn digest(s: []const u8) bool {
    if (s.len != 64) return false;
    for (s) |c| if (!std.ascii.isDigit(c) and !(c >= 'a' and c <= 'f')) return false;
    return true;
}
