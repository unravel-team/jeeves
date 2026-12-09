// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const R = @import("runtime.zig").Runtime;
const Dir = std.Io.Dir;
const Action = @import("skill_install.zig").Action;
const marker = ".jeeves-skill-setup";
const guide_bytes = @embedFile("assets/management/jeeves/skills/plugin/SKILL.md");
const claude = .{
    .path = ".claude/skills/jeeves",
    .files = [_][]const u8{ ".claude-plugin/plugin.json", "skills/plugin/SKILL.md" },
    .directories = [_][]const u8{ ".claude-plugin", "skills", "skills/plugin" },
    .assets = .{ @embedFile("assets/management/jeeves/.claude-plugin/plugin.json"), guide_bytes },
};
const agy = .{
    .path = ".gemini/config/plugins/jeeves",
    .files = [_][]const u8{ "plugin.json", "skills/jeeves-plugin/SKILL.md" },
    .directories = [_][]const u8{ "skills", "skills/jeeves-plugin" },
    .assets = .{ "{\"name\":\"jeeves\",\"version\":\"1.0.0\",\"description\":\"Manage Jeeves plugins\"}\n", "---\nname: jeeves-plugin\n" ++ guide_bytes["---\nname: plugin\n".len..] },
};

fn proof(r: *R, manifest: []const u8, guide: []const u8) ![]const u8 {
    const hash = @import("skills.zig").hash;
    return std.fmt.allocPrint(r.a, "Installed by jeeves skill setup: jeeves:plugin\n{s}\n{s}\n", .{ hash(manifest), hash(guide) });
}
fn inspect(comptime host: anytype, r: *R, dir: Dir) !enum { installed, outdated, unmanaged } {
    const files = host.files;
    const directories = host.directories;
    const assets = host.assets;
    // Do not adopt a plugin containing extra commands, hooks, or links.
    var walker = try dir.walk(r.a);
    defer walker.deinit();
    var count: usize = 0;
    while (try walker.next(r.io)) |e| {
        const valid = switch (e.kind) {
            .directory => for (directories) |d| {
                if (std.mem.eql(u8, d, e.path)) break true;
            } else false,
            .file => for (files ++ .{marker}) |f| {
                if (std.mem.eql(u8, f, e.path)) break true;
            } else false,
            else => false,
        };
        if (!valid) return .unmanaged;
        count += 1;
    }
    if (count != files.len + directories.len + 1) return .unmanaged;
    const manifest = try dir.readFileAlloc(r.io, files[0], r.a, .limited(65536));
    const guide = try dir.readFileAlloc(r.io, files[1], r.a, .limited(65536));
    const signature = try dir.readFileAlloc(r.io, marker, r.a, .limited(256));
    if (!std.mem.eql(u8, signature, try proof(r, manifest, guide))) return .unmanaged;
    return if (std.mem.eql(u8, manifest, assets[0]) and std.mem.eql(u8, guide, assets[1])) .installed else .outdated;
}
pub fn run(r: *R, base: []const u8, action: Action, out: *std.Io.Writer) !void {
    try install(claude, r, base, action, out);
    try install(agy, r, base, action, out);
}
fn install(comptime host: anytype, r: *R, base: []const u8, action: Action, out: *std.Io.Writer) !void {
    const directories = host.directories;
    const files = host.files;
    const assets = host.assets;
    var path = base;
    var it = std.mem.tokenizeScalar(u8, host.path, '/');
    while (it.next()) |part| {
        path = try r.path(&.{ path, part });
        const stat = Dir.cwd().statFile(r.io, path, .{ .follow_symlinks = false }) catch |e| switch (e) {
            error.FileNotFound => {
                if (action != .setup) return out.print("missing: {s}\n", .{path});
                try Dir.cwd().createDir(r.io, path, .fromMode(0o700));
                if (!std.mem.eql(u8, part, "jeeves")) continue;
                var dir = try Dir.cwd().openDir(r.io, path, .{ .follow_symlinks = false });
                defer dir.close(r.io);
                inline for (directories) |d| try dir.createDir(r.io, d, .fromMode(0o700));
                inline for (files, assets) |f, bytes| try dir.writeFile(r.io, .{ .sub_path = f, .data = bytes, .flags = .{ .exclusive = true } });
                try dir.writeFile(r.io, .{ .sub_path = marker, .data = try proof(r, assets[0], assets[1]), .flags = .{ .exclusive = true } });
                return out.print("created: {s}\n", .{path});
            },
            else => return e,
        };
        if (stat.kind != .directory) {
            if (action == .status) return out.print("unmanaged: {s}\n", .{path});
            return r.fail("unmanaged plugin path: {s}", .{path});
        }
    }
    var dir = try Dir.cwd().openDir(r.io, path, .{ .iterate = true, .follow_symlinks = false });
    defer dir.close(r.io);
    const state = inspect(host, r, dir) catch |e| switch (e) {
        error.StreamTooLong => .unmanaged,
        else => return e,
    };
    if (action == .status) return out.print("{s}: {s}\n", .{ @tagName(state), path });
    if (state == .unmanaged) return r.fail("unmanaged or edited plugin retained: {s}", .{path});
    if (action == .remove) {
        inline for (files ++ .{marker}) |f| try dir.deleteFile(r.io, f);
        inline for (0..directories.len) |n| try dir.deleteDir(r.io, directories[directories.len - n - 1]);
        try Dir.cwd().deleteDir(r.io, path);
        return out.print("removed: {s}\n", .{path});
    }
    if (state == .outdated) {
        inline for (files, assets) |f, bytes| try @import("util").files.atomicBytes(r, try r.path(&.{ path, f }), bytes);
        try @import("util").files.atomicBytes(r, try r.path(&.{ path, marker }), try proof(r, assets[0], assets[1]));
        return out.print("updated: {s}\n", .{path});
    }
    // An unchanged setup is silent, like the other managed skills.
}
