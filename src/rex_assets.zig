// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const safe = @import("confined.zig");
const Runtime = @import("runtime.zig").Runtime;
const Instance = @import("instance.zig").Instance;
const Dir = std.Io.Dir;
const Str = []const u8;
const eq = std.mem.eql;
const names = [_]Str{ "actions.lua", "cockpit_core.lua", "cockpit_plugin.lua", "bridge.lua" };
const marker = ".jeeves-rex.json";
const Receipt = struct { name: Str, sha256: Str };
const State = enum { installed, outdated, missing, modified };
const Asset = struct { name: Str, sha256: Str, state: State = .missing };
const Bundle = struct {
    contents: [names.len]Str,
    receipt: [names.len]Receipt,
    assets: [names.len]Asset,
    state: State = .missing,

    fn inspect(b: *Bundle, r: *Runtime, d: Dir) !void {
        var st: std.c.Stat = undefined;
        if (std.c.fstat(d.handle, &st) != 0 or st.uid != std.c.getuid() or (try d.stat(r.io)).permissions.toMode() & 0o777 != 0o700) return error.UnsafePath;
        var it = d.iterate();
        while (try it.next(r.io)) |entry| {
            if (entry.kind != .file) return error.UnsafePath;
            if (eq(u8, entry.name, marker)) continue;
            for (names) |name| {
                if (eq(u8, name, entry.name)) break;
            } else return error.ForeignFile;
        }
        const proof = try safe.readAt(r, d, marker);
        const old = try std.json.parseFromSliceLeaky([names.len]Receipt, r.a, proof, .{});
        if (!eq(u8, proof, try std.json.Stringify.valueAlloc(r.a, old, .{}))) return error.InvalidReceipt;
        b.state = .installed;
        for (&b.assets, old) |*asset, rec| {
            if (!eq(u8, rec.name, asset.name) or rec.sha256.len != 64) return error.InvalidReceipt;
            const data = safe.readAt(r, d, rec.name) catch |err| switch (err) {
                error.FileNotFound => {
                    if (b.state != .modified) b.state = .missing;
                    continue;
                },
                else => return err,
            };
            asset.state = if (!eq(u8, rec.sha256, try safe.digest(r, data))) .modified else if (!eq(u8, rec.sha256, asset.sha256)) .outdated else .installed;
            if (asset.state == .modified or b.state == .installed) b.state = asset.state;
        }
    }
};

// Decimal byte escapes work in Lua 5.1, including before a digit.
fn quote(r: *Runtime, s: Str) !Str {
    var w: std.Io.Writer.Allocating = .init(r.a);
    try w.writer.writeByte('"');
    for (s) |c| {
        if (c < 32 or c >= 127 or c == '"' or c == '\\') try w.writer.print("\\{d:0>3}", .{c}) else try w.writer.writeByte(c);
    }
    try w.writer.writeByte('"');
    return w.written();
}
fn install(r: *Runtime, d: Dir, name: Str, data: Str, replace: bool) !void {
    var tmp = try d.createFileAtomic(r.io, name, .{ .replace = replace, .permissions = .fromMode(0o600) });
    defer tmp.deinit(r.io);
    try tmp.file.writeStreamingAll(r.io, data);
    if (replace) try tmp.replace(r.io) else try tmp.link(r.io);
}
pub fn run(i: Instance, o: @import("cli.zig").Options, out: *std.Io.Writer) !void {
    const r = i.r;
    const path = try r.path(&.{ i.base_state, "rex" });
    const include = try std.fmt.allocPrint(r.a, "dofile({s})", .{try quote(r, try r.path(&.{ path, names[0] }))});
    const header = try std.fmt.allocPrint(r.a, "local dir,home,exe = {s},{s},{s}\n", .{ try quote(r, path), try quote(r, i.root), try quote(r, try std.process.executablePathAlloc(r.io, r.a)) });
    var b: Bundle = .{ .assets = undefined, .contents = undefined, .receipt = undefined };
    inline for (names, 0..) |name, n| {
        const source = @embedFile("assets/rex/" ++ name);
        b.contents[n] = if (eq(u8, name, "actions.lua") or eq(u8, name, "cockpit_plugin.lua")) try std.mem.concat(r.a, u8, &.{ header, source }) else source;
        const hash = try safe.digest(r, b.contents[n]);
        b.assets[n] = .{ .name = name, .sha256 = hash };
        b.receipt[n] = .{ .name = name, .sha256 = hash };
    }
    const write = !o.dry_run and o.rex_action != .status;
    if (write and o.rex_action == .setup) _ = try Dir.cwd().createDirPathStatus(r.io, i.base_state, .fromMode(0o700));
    var base = safe.directory(r, i.base_state, "") catch |err| switch (err) {
        error.FileNotFound => null,
        else => return err,
    };
    defer if (base) |*d| d.close(r.io);
    var existing: ?Dir = null;
    defer if (existing) |*d| d.close(r.io);
    if (base) |root| {
        existing = root.openDir(r.io, "rex", .{ .follow_symlinks = false, .iterate = true }) catch |err| switch (err) {
            error.FileNotFound => null,
            else => blk: {
                b.state = .modified;
                break :blk null;
            },
        };
        if (existing) |d| b.inspect(r, d) catch {
            b.state = .modified;
        };
    }
    if (write and b.state == .modified) return r.fail("refusing modified or foreign Rex files, unsafe permissions or symlinks: {s}", .{path});
    if (write and o.rex_action == .setup and b.state != .installed) {
        const upgrade = existing != null;
        if (!upgrade) {
            try base.?.createDir(r.io, "rex", .fromMode(0o700));
            existing = try base.?.openDir(r.io, "rex", .{ .follow_symlinks = false });
        }
        for (&b.assets, b.contents) |*a, data| {
            if (a.state != .installed) try install(r, existing.?, a.name, data, a.state == .outdated);
            a.state = .installed;
        }
        try install(r, existing.?, marker, try std.json.Stringify.valueAlloc(r.a, b.receipt, .{}), upgrade);
        b.state = .installed;
    }
    if (write and o.rex_action == .remove and existing != null) {
        for (&b.assets) |*a| {
            if (a.state != .missing) try existing.?.deleteFile(r.io, a.name);
            a.state = .missing;
        }
        try existing.?.deleteFile(r.io, marker);
        try base.?.deleteDir(r.io, "rex");
        b.state = .missing;
    }
    const wrapper = try std.fmt.allocPrint(r.a, "dofile({s})", .{try quote(r, try r.path(&.{ path, "cockpit_plugin.lua" }))});
    const plugin = "rex.plugin{name='org.jeeves.cockpit', module='jeeves_cockpit'}";
    const note = "No Rex configuration changed. Attached clients can see and submit cockpit replies. Never type secrets or credentials in a shared session.";
    if (o.json) {
        try std.json.Stringify.value(.{ .status = "ok", .schema = 1, .directory = path, .state = b.state, .assets = b.assets, .include = include, .wrapper = wrapper, .plugin = plugin, .note = note, .dry_run = o.dry_run }, .{}, out);
        return out.writeByte('\n');
    }
    try out.print("{s}: {s}\n", .{ path, @tagName(b.state) });
    for (b.assets) |a| try out.print("{s} {s} {s}\n", .{ a.name, @tagName(a.state), a.sha256 });
    try out.print("{s} in the server's init.lua:\n{s}\n{s}\n", .{ if (b.state == .modified) "Conflict: do not load this line" else if (o.rex_action == .remove) "Remove this line" else "After setup, add this line", include, note });
    if (b.state != .modified and o.rex_action != .remove) try out.print("Optional: create jeeves_cockpit.lua beside init.lua with:\n{s}\nThen add to init.lua:\n{s}\n", .{ wrapper, plugin });
}
