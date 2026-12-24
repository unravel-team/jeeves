// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Runtime = @import("runtime.zig").Runtime;
const skills = @import("skills.zig");
const Dir = std.Io.Dir;
const eq = std.mem.eql;
pub const extension = @embedFile("assets/jeeves-pi.ts");
const management = @embedFile("assets/jeeves-management.ts");
fn extensionFor(name: []const u8) ?[]const u8 {
    if (eq(u8, name, "jeeves-pi")) return extension;
    if (eq(u8, name, "jeeves-management")) return management;
    return null;
}
const marker = ".jeeves-skill-setup";
pub const Action = enum { setup, status, remove };
const State = enum { missing, installed, outdated, unmanaged };

fn kind(r: *Runtime, path: []const u8) !?std.Io.File.Kind {
    const stat = Dir.cwd().statFile(r.io, path, .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return r.failPath("inspect", path, err),
    };
    return stat.kind;
}
fn report(out: *std.Io.Writer, label: []const u8, path: []const u8) !void {
    try out.print("{s}: {s}\n", .{ label, path });
    try out.flush();
}
fn mkdir(r: *Runtime, path: []const u8, out: *std.Io.Writer) !void {
    try Dir.cwd().createDir(r.io, path, .default_dir);
    try report(out, "created", path);
}
fn write(r: *Runtime, path: []const u8, bytes: []const u8, out: *std.Io.Writer) !void {
    const f = try Dir.cwd().createFile(r.io, path, .{ .exclusive = true });
    defer f.close(r.io);
    try f.writeStreamingAll(r.io, bytes);
    try report(out, "created", path);
}
fn unlink(r: *Runtime, path: []const u8, out: *std.Io.Writer) !void {
    try Dir.cwd().deleteFile(r.io, path);
    try report(out, "removed", path);
}
fn receipt(r: *Runtime, name: []const u8, bytes: []const u8) ![]const u8 {
    return std.fmt.allocPrint(r.a, "Installed by jeeves skill setup: {s}\nSHA256 {s}\n", .{ name, skills.hash(bytes) });
}
fn loader(r: *Runtime, name: []const u8) ![]const u8 {
    const full = try skills.skill(r, name, null);
    const end = std.mem.indexOf(u8, full, "\n---\n") orelse unreachable;
    return std.fmt.allocPrint(r.a, "{s}\n<!-- Managed by jeeves skill setup -->\nRun `jeeves skill show {s}` and follow the printed guide.\n", .{ full[0 .. end + 5], name });
}
const Place = struct {
    path: []const u8,
    filename: []const u8,
    guide: []const u8,
    proof: []const u8,
    name: []const u8,
    fn init(r: *Runtime, root: []const u8, name: []const u8) !Place {
        const path = try r.path(&.{ root, name });
        const filename = if (extensionFor(name) != null) "index.ts" else "SKILL.md";
        return .{ .path = path, .filename = filename, .guide = try r.path(&.{ path, filename }), .proof = try r.path(&.{ path, marker }), .name = name };
    }
    fn inspect(p: Place, r: *Runtime, link: ?[]const u8) !State {
        const k = try kind(r, p.path) orelse return .missing;
        if (link) |dest| {
            if (k != .sym_link) return .unmanaged;
            var buf: [Dir.max_path_bytes]u8 = undefined;
            const n = try Dir.cwd().readLink(r.io, p.path, &buf);
            return if (eq(u8, dest, buf[0..n])) .installed else .unmanaged;
        }
        if (k != .directory) return .unmanaged;
        var dir = try Dir.cwd().openDir(r.io, p.path, .{ .iterate = true, .follow_symlinks = false });
        defer dir.close(r.io);
        var iter = dir.iterate();
        var count: usize = 0;
        while (try iter.next(r.io)) |entry| {
            if (entry.kind != .file or !(eq(u8, entry.name, p.filename) or eq(u8, entry.name, marker))) return .unmanaged;
            count += 1;
        }
        if (count != 2) return .unmanaged;
        const proof = dir.readFileAlloc(r.io, marker, r.a, .limited(256)) catch |err| switch (err) {
            error.StreamTooLong => return .unmanaged,
            else => return err,
        };
        const bytes = dir.readFileAlloc(r.io, p.filename, r.a, .limited(64 * 1024)) catch |err| switch (err) {
            error.StreamTooLong => return .unmanaged,
            else => return err,
        };
        if (!eq(u8, proof, try receipt(r, p.name, bytes))) return .unmanaged;
        if (extensionFor(p.name)) |expected| if (!eq(u8, bytes, expected)) return .outdated;
        return .installed;
    }
};
/// Plugin loaders share the built-in ownership check, but the receipt names the
/// qualified asset, not the directory slug. Never infer ownership from a prefix.
fn pluginPlace(r: *Runtime, root: []const u8, id: []const u8, asset: []const u8) !Place {
    var place = try Place.init(r, root, try std.fmt.allocPrint(r.a, "jeeves-plugin-{s}--{s}", .{ id, asset }));
    place.name = try std.mem.concat(r.a, u8, &.{ id, "/", asset });
    return place;
}
fn installedRoot(r: *Runtime, rel: []const u8, create: bool) !?[]const u8 {
    var root = try r.realPath(r.env.get("HOME") orelse return error.MissingHome);
    var it = std.mem.splitScalar(u8, rel, '/');
    while (it.next()) |part| {
        root = try r.path(&.{ root, part });
        if (try kind(r, root)) |k| {
            if (k != .directory) return r.fail("unmanaged skill ancestor: {s}", .{root});
        } else if (create) {
            try Dir.cwd().createDir(r.io, root, .fromMode(0o700));
        } else return null;
    }
    return root;
}
const plugin_locations = [_][]const u8{ ".agents/skills", ".claude/skills" };
fn dropPlace(r: *Runtime, p: Place) !void {
    try Dir.cwd().deleteFile(r.io, p.guide);
    try Dir.cwd().deleteFile(r.io, p.proof);
    try Dir.cwd().deleteDir(r.io, p.path);
}
pub fn plugin(r: *Runtime, action: Action, id: []const u8, asset: []const u8, out: *std.Io.Writer) !void {
    var places: [plugin_locations.len]?Place = @splat(null);
    for (plugin_locations, 0..) |rel, n| {
        const root = (try installedRoot(r, rel, action == .setup)) orelse {
            try report(out, "missing", rel);
            continue;
        };
        const p = try pluginPlace(r, root, id, asset);
        const state = try p.inspect(r, null);
        if (state == .unmanaged and action != .status) return r.fail("unmanaged or edited loader retained: {s}", .{p.path});
        if (action == .status or (action == .setup and state == .installed) or (action == .remove and state == .missing)) {
            try report(out, @tagName(state), p.path);
            continue;
        }
        places[n] = p;
    }
    for (places) |item| if (item) |p| {
        if (action == .remove) {
            try dropPlace(r, p);
            try report(out, "removed", p.path);
        } else {
            const slug = std.fs.path.basename(p.path);
            const bytes = try std.fmt.allocPrint(r.a, "---\nname: {s}\ndescription: Load the {s} plugin skill.\n---\nRun `jeeves skill show {s}` and follow the printed guide.\n", .{ slug, p.name, p.name });
            try mkdir(r, p.path, out);
            try write(r, p.guide, bytes, out);
            try write(r, p.proof, try receipt(r, p.name, bytes), out);
        }
    };
}
pub fn removePluginLoaders(r: *Runtime, id: []const u8) !void {
    const prefix = try std.fmt.allocPrint(r.a, "jeeves-plugin-{s}--", .{id});
    for (plugin_locations) |rel| {
        const root = (try installedRoot(r, rel, false)) orelse continue;
        var dir = try Dir.cwd().openDir(r.io, root, .{ .iterate = true, .follow_symlinks = false });
        defer dir.close(r.io);
        var places: std.ArrayList(Place) = .empty;
        var it = dir.iterate();
        while (try it.next(r.io)) |e| {
            if (e.kind != .directory or !std.mem.startsWith(u8, e.name, prefix)) continue;
            const asset = e.name[prefix.len..];
            if (!@import("plugin_manifest.zig").name(asset)) continue;
            const p = try pluginPlace(r, root, id, asset);
            if (try p.inspect(r, null) == .installed) try places.append(r.a, p);
        }
        for (places.items) |p| try dropPlace(r, p);
    }
}
/// Only choose an installed extension if it is still the bundled version.
pub fn installedExtension(r: *Runtime) !?[]const u8 {
    var root = r.env.get("HOME") orelse return null;
    if (!std.fs.path.isAbsolute(root)) return null;
    for ([_][]const u8{ ".pi", "agent", "extensions" }) |part| {
        root = try r.path(&.{ root, part });
        if (try kind(r, root) != .directory) return null;
    }
    const p = try Place.init(r, root, "jeeves-pi");
    if (try p.inspect(r, null) != .installed) return null;
    return p.guide;
}
fn location(r: *Runtime, action: Action, base: []const u8, rel: []const u8, legacy: bool, links: bool, ext: bool, out: *std.Io.Writer) !void {
    var root = base;
    var parts = std.mem.tokenizeScalar(u8, rel, '/');
    while (parts.next()) |part| {
        root = try r.path(&.{ root, part });
        if (try kind(r, root)) |k| {
            if (k != .directory) {
                try report(out, if (legacy) "legacy unmanaged" else "unmanaged", root);
                if (legacy or action == .status) return;
                return r.fail("unmanaged skill ancestor: {s}", .{root});
            }
        } else if (action == .setup and !legacy) try mkdir(r, root, out);
    }
    const names: []const []const u8 = if (ext) &.{ "jeeves-pi", "jeeves-management" } else &skills.names;
    for (names) |name| {
        const p = try Place.init(r, root, name);
        const link = if (links) try std.fmt.allocPrint(r.a, "../../.agents/skills/{s}", .{name}) else null;
        var state = try p.inspect(r, link);
        if (links and state == .installed) {
            const canonical = try Place.init(r, try r.path(&.{ base, ".agents/skills" }), name);
            if (try kind(r, try r.path(&.{ base, ".agents" })) != .directory or try kind(r, try r.path(&.{ base, ".agents/skills" })) != .directory or try canonical.inspect(r, null) != .installed) state = .unmanaged;
        }
        // An old loader location with nothing in it needs no line.
        if (legacy and state == .missing and action == .status) continue;
        if (action == .status or state == .unmanaged) {
            const label = if (legacy) try std.fmt.allocPrint(r.a, "legacy {s}", .{@tagName(state)}) else @tagName(state);
            try report(out, label, p.path);
            if (!legacy and action != .status and state == .unmanaged) return r.fail("unmanaged skill: {s}", .{p.path});
            continue;
        }
        if (state == .outdated and action == .setup) {
            try @import("util").files.atomicBytes(r, p.guide, extensionFor(name).?);
            try @import("util").files.atomicBytes(r, p.proof, try receipt(r, p.name, extensionFor(name).?));
            try report(out, "updated", p.path);
        } else if (action == .remove or legacy) {
            if (state == .missing) continue;
            if (links) {
                try unlink(r, p.path, out);
                continue;
            }
            try unlink(r, p.guide, out);
            try unlink(r, p.proof, out);
            try Dir.cwd().deleteDir(r.io, p.path);
            try report(out, "removed", p.path);
        } else if (state == .missing) {
            if (link) |dest| {
                try Dir.cwd().symLink(r.io, dest, p.path, .{ .is_directory = true });
                try report(out, "created", p.path);
            } else {
                const bytes = if (ext) extensionFor(name).? else try loader(r, name);
                try mkdir(r, p.path, out);
                try write(r, p.guide, bytes, out);
                try write(r, p.proof, try receipt(r, name, bytes), out);
            }
        }
    }
}
pub fn run(r: *Runtime, action: Action, args: []const []const u8, out: *std.Io.Writer) !void {
    var project = false;
    var target: ?[]const u8 = null;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (eq(u8, arg, "--help") or eq(u8, arg, "-h")) return @import("cli.zig").flagError(r, .skill, "help requested", .{});
        if (eq(u8, arg, "--project") and !project) project = true else if (eq(u8, arg, "--target") and i + 1 < args.len and target == null) {
            i += 1;
            if (@import("cli.zig").flagShaped(args[i])) return @import("cli.zig").flagError(r, .skill, "flag --target requires a value", .{});
            target = args[i];
        } else if (std.mem.startsWith(u8, arg, "--target=") and target == null) target = arg[9..] else return @import("cli.zig").flagError(r, .skill, "unexpected argument: {s}", .{arg});
    }
    if (target) |t| {
        if (project or t.len == 0) return r.usage("specify one skill destination", .{});
        const absolute = try @import("instance.zig").resolvePath(r, try std.process.currentPathAlloc(r.io, r.a), t);
        // Treat the existing parent as the caller-selected root, not a managed directory.
        var base = std.fs.path.dirname(absolute) orelse return r.usage("invalid target", .{});
        while (try kind(r, base) == null) base = std.fs.path.dirname(base) orelse return error.FileNotFound;
        return location(r, action, base, std.mem.trimStart(u8, absolute[base.len..], "/"), false, false, false, out);
    }
    const base = if (project) try std.process.currentPathAlloc(r.io, r.a) else r.env.get("HOME") orelse return r.fail("HOME is required for user skills", .{});
    if (!std.fs.path.isAbsolute(base)) return r.fail("skill root must be absolute", .{});
    if (project and action == .remove) try location(r, action, base, ".claude/skills", false, true, false, out);
    try location(r, action, base, ".agents/skills", false, false, false, out);
    if (!(project and action == .remove)) try location(r, action, base, ".claude/skills", false, project, false, out);
    if (!project) {
        try @import("management_install.zig").run(r, base, action, out);
        try location(r, action, base, ".pi/agent/skills", true, false, false, out);
        try location(r, action, base, ".pi/agent/extensions", false, false, true, out);
    }
}
