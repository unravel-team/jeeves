// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const R = @import("runtime.zig").Runtime;
const Dir = std.Io.Dir;
pub const V = std.json.Value;
pub const limit = 64 * 1024;
pub fn eq(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}
pub fn name(s: []const u8, id: bool) bool {
    if (s.len == 0 or s.len > 64 or !std.ascii.isLower(s[0])) return false;
    for (s) |c| if (!std.ascii.isLower(c) and !std.ascii.isDigit(c) and c != '_' and (id or c != '-')) return false;
    return true;
}
pub fn path(s: []const u8) bool {
    if (s.len > 1024) return false;
    var it = std.mem.splitScalar(u8, s, '/');
    while (it.next()) |p| {
        if (p.len == 0 or eq(p, ".") or eq(p, "..")) return false;
        for (p) |c| if (!std.ascii.isAlphanumeric(c) and c != '.' and c != '-' and c != '_') return false;
    }
    return true;
}
pub const version = @import("release_info.zig").isVersion;
pub fn newer(s: []const u8, old: []const u8) bool {
    var a = std.mem.splitScalar(u8, s, '.');
    var b = std.mem.splitScalar(u8, old, '.');
    while (a.next()) |n| {
        const o = b.next().?;
        if (n.len != o.len) return n.len > o.len;
        if (!eq(n, o)) return std.mem.order(u8, n, o) == .gt;
    }
    return false;
}
fn display(s: []const u8) bool {
    var it = (std.unicode.Utf8View.init(s) catch return false).iterator();
    while (it.nextCodepoint()) |c| if (c < 32 or (c >= 127 and c <= 159) or c == 0x2028 or c == 0x2029) return false;
    return true;
}
fn fields(v: V, required: []const []const u8, optional: []const []const u8) bool {
    if (v != .object) return false;
    for (required) |k| if (!v.object.contains(k)) return false;
    for (v.object.keys()) |k| {
        for (required) |key| {
            if (eq(k, key)) break;
        } else {
            for (optional) |key| {
                if (eq(k, key)) break;
            } else return false;
        }
    }
    return true;
}
pub fn str(v: V, k: []const u8) []const u8 {
    return v.object.get(k).?.string;
}
pub fn list(v: V, k: []const u8) []const V {
    return if (v.object.get(k)) |x| x.array.items else &.{};
}
fn strings(v: V, keys: []const []const u8) bool {
    if (!fields(v, keys, &.{})) return false;
    for (keys) |k| if (v.object.get(k).? != .string) return false;
    return true;
}
fn bad(r: *R, field: []const u8) error{ Reported, OutOfMemory } {
    return r.fail("invalid plugin.json field: {s}", .{field});
}
pub fn parse(r: *R, bytes: []const u8) !V {
    if (bytes.len > limit or !std.unicode.utf8ValidateSlice(bytes)) return bad(r, "size or UTF-8");
    const v = std.json.parseFromSliceLeaky(V, r.a, bytes, .{}) catch return r.fail("plugin.json: malformed JSON or duplicate key", .{});
    const required = [_][]const u8{ "api", "id", "version", "description", "entry", "commands", "skills", "hooks", "prerequisites" };
    if (v != .object) return r.fail("plugin.json must be an object", .{});
    for (required) |key| if (!v.object.contains(key)) return r.fail("plugin.json: missing field {s}", .{key});
    for (v.object.keys()) |key| {
        for (required ++ [_][]const u8{ "prompts", "config_example", "metadata" }) |known| {
            if (eq(known, key)) break;
        } else return r.fail("plugin.json: unknown field {s}", .{key});
    }
    const api = v.object.get("api").?;
    if (api != .integer or api.integer != 1) return bad(r, "api");
    for ([_][]const u8{ "id", "version", "description", "entry" }) |k| if (v.object.get(k).? != .string) return bad(r, k);
    if (!name(str(v, "id"), true)) return bad(r, "id");
    if (!version(str(v, "version"))) return bad(r, "version");
    const d = str(v, "description");
    if (d.len == 0 or d.len > 240 or !display(d)) return bad(r, "description");
    if (!path(str(v, "entry"))) return bad(r, "entry");
    if (v.object.get("config_example")) |x| if (x != .string or !path(x.string)) return bad(r, "config_example");
    if (v.object.get("metadata")) |x| {
        if (x != .object) return bad(r, "metadata");
        for (x.object.keys(), x.object.values()) |k, y| if (!display(k) or y != .string or !display(y.string)) return bad(r, "metadata");
    }
    for ([_][]const u8{ "hooks", "commands", "skills", "prompts", "prerequisites" }) |k| if (v.object.get(k)) |x| {
        if (x != .array or x.array.items.len > 128) return bad(r, k);
    };
    const hooks = list(v, "hooks");
    if (hooks.len > 1) return bad(r, "hooks");
    for (hooks) |h| {
        if (!fields(h, &.{ "name", "effects" }, &.{}) or h.object.get("name").? != .string or !eq(str(h, "name"), "watch.tick")) return bad(r, "hooks.name");
        const e = h.object.get("effects").?;
        if (e != .array or e.array.items.len > 1) return bad(r, "hooks.effects");
        for (e.array.items) |x| if (x != .string or !eq(x.string, "worker.request") or list(v, "prompts").len == 0) return bad(r, "hooks.effects");
    }
    for (list(v, "commands"), 0..) |c, i| {
        if (!strings(c, &.{ "name", "home", "role", "mode" }) or !name(str(c, "name"), false)) return bad(r, "commands");
        for (list(v, "commands")[0..i]) |p| if (eq(str(p, "name"), str(c, "name"))) return bad(r, "commands.name duplicate");
        const h = str(c, "home");
        const role = str(c, "role");
        const mode = str(c, "mode");
        if (!eq(h, "optional") and !eq(h, "required")) return bad(r, "commands.home");
        if (!eq(role, "any") and !(eq(role, "main") and eq(h, "required"))) return bad(r, "commands.role");
        if (!eq(mode, "command") and !(eq(mode, "watch.tick") and eq(role, "main") and hooks.len == 1)) return bad(r, "commands.mode");
    }
    var assets: std.StringHashMap(void) = .init(r.a);
    for ([_][]const u8{ "skills", "prompts" }) |k| for (list(v, k)) |x| {
        if (!strings(x, &.{ "name", "file" }) or !name(str(x, "name"), false) or !path(str(x, "file"))) return bad(r, k);
        if ((try assets.getOrPut(str(x, "name"))).found_existing) return r.fail("plugin.json {s}: duplicate asset name {s}", .{ k, str(x, "name") });
    };
    if (hooks.len == 1 and list(hooks[0], "effects").len != 0) {
        for (list(v, "prompts")) |p| {
            if (eq(str(p, "name"), "review")) break;
        } else return bad(r, "worker.request requires the review prompt");
    }
    for (list(v, "prerequisites"), 0..) |x, i| {
        if (!strings(x, &.{ "kind", "value" })) return bad(r, "prerequisites");
        const k = str(x, "kind");
        const p = str(x, "value");
        if (!path(p) or !(eq(k, "file") or (eq(k, "executable") and std.mem.indexOfScalar(u8, p, '/') == null))) return bad(r, "prerequisites");
        for (list(v, "prerequisites")[0..i]) |prev| if (eq(k, str(prev, "kind")) and eq(p, str(prev, "value"))) return bad(r, "prerequisites duplicate");
    }
    return v;
}
/// Resolve each component relative to its opened parent, never through a link.
pub fn file(r: *R, root: Dir, relative: []const u8) !std.Io.File {
    if (!path(relative)) return error.InvalidPluginPath;
    var parent = root;
    defer if (parent.handle != root.handle) parent.close(r.io);
    var it = std.mem.splitScalar(u8, relative, '/');
    var p = it.next().?;
    while (it.next()) |next| {
        const child = try parent.openDir(r.io, p, .{ .follow_symlinks = false });
        if (parent.handle != root.handle) parent.close(r.io);
        parent = child;
        p = next;
    }
    const stat = try parent.statFile(r.io, p, .{ .follow_symlinks = false });
    if (stat.kind != .file or stat.nlink != 1) return error.NotRegularPluginFile;
    const f = try parent.openFile(r.io, p, .{ .follow_symlinks = false, .allow_directory = false });
    errdefer f.close(r.io);
    const actual = try f.stat(r.io);
    if (actual.kind != .file or actual.nlink != 1) return error.NotRegularPluginFile;
    return f;
}
pub fn text(r: *R, root: Dir, p: []const u8) ![]const u8 {
    const f = file(r, root, p) catch |err| return r.failPath("read package file", p, err);
    defer f.close(r.io);
    var buf: [4096]u8 = undefined;
    var reader = f.reader(r.io, &buf);
    const bytes = reader.interface.allocRemaining(r.a, .limited(limit)) catch |err| return r.failPath("read package file", p, err);
    if (!std.unicode.utf8ValidateSlice(bytes) or std.mem.indexOfScalar(u8, bytes, 0) != null) return r.fail("invalid UTF-8 or NUL in {s}", .{p});
    return bytes;
}
pub fn load(r: *R, root: Dir) !V {
    const v = try parse(r, try text(r, root, "plugin.json"));
    const entry = str(v, "entry");
    const f = file(r, root, entry) catch |err| return r.failPath("open entry", entry, err);
    defer f.close(r.io);
    if ((try f.stat(r.io)).permissions.toMode() & 0o111 == 0) return r.fail("entry is not executable: {s}", .{entry});
    for ([_][]const u8{ "skills", "prompts" }) |k| for (list(v, k)) |x| {
        _ = try text(r, root, str(x, "file"));
    };
    for (list(v, "prerequisites")) |x| {
        if (!eq(str(x, "kind"), "file")) continue;
        const p = str(x, "value");
        const prereq = file(r, root, p) catch |err| switch (err) {
            error.FileNotFound => continue,
            else => return r.failPath("check prerequisite", p, err),
        };
        prereq.close(r.io);
    }
    if (v.object.get("config_example")) |x| {
        const config = try std.json.parseFromSliceLeaky(V, r.a, try text(r, root, x.string), .{});
        if (config != .object) return bad(r, "config_example");
    }
    return v;
}
