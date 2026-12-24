// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const Runtime = @import("runtime.zig").Runtime;

pub fn preferred(r: *Runtime, tool: []const u8) ![]const u8 {
    const path = try @import("process.zig").lookPath(r, if (tool.len == 0) "jj" else tool);
    std.Io.Dir.cwd().access(r.io, path, .{ .execute = true }) catch return "git";
    return "jj";
}
pub fn history(v: []const u8) []const u8 {
    return if (std.mem.eql(u8, v, "jj")) "Use jj for local history. Start each task in a fresh change, describe small logical changes with conventional-commit messages, and leave a fresh empty change. Use jj workspace add for sibling workspaces. Existing Git-only repositories use git, conventional commits and a clean worktree instead." else "Use git for local history. Start each task with a clean worktree and commit small logical changes with conventional-commit messages. Leave a clean worktree. Use git worktree add --detach for sibling workspaces; do not create branches unless asked.";
}

pub fn exists(i: Instance, path: []const u8) bool {
    _ = std.Io.Dir.cwd().statFile(i.r.io, path, .{}) catch return false;
    return true;
}
// Linked worktrees and jj workspaces point back to a primary checkout.
pub fn primaryCheckout(i: Instance, path: []const u8) !bool {
    for ([_][]const u8{ ".git", ".jj/repo" }) |marker| {
        const st = std.Io.Dir.cwd().statFile(i.r.io, try i.r.path(&.{ path, marker }), .{ .follow_symlinks = false }) catch continue;
        if (st.kind == .directory) return true;
    }
    return false;
}
pub fn useJJ(i: Instance, repo: []const u8) !bool {
    const st = std.Io.Dir.cwd().statFile(i.r.io, try i.r.path(&.{ repo, ".jj" }), .{}) catch return false;
    if (st.kind != .directory) return false;
    std.Io.Dir.cwd().access(i.r.io, try @import("process.zig").lookPath(i.r, i.config.tools.jj), .{ .execute = true }) catch return false;
    return true;
}
pub fn jjRead(i: Instance, repo: []const u8, args: []const []const u8) ![]const u8 {
    return i.command(i.config.tools.jj, try std.mem.concat(i.r.a, []const u8, &.{ &.{ "--ignore-working-copy", "--color=never", "-R", repo }, args }));
}
pub fn gitRead(i: Instance, repo: []const u8, args: []const []const u8) ![]const u8 {
    return i.command(i.config.tools.git, try std.mem.concat(i.r.a, []const u8, &.{ &.{ "--no-optional-locks", "-c", "core.fsmonitor=false", "-C", repo }, args }));
}
pub fn contained(root: []const u8, path: []const u8) bool {
    return std.mem.eql(u8, root, path) or (std.mem.startsWith(u8, path, root) and (std.mem.eql(u8, root, "/") or (path.len > root.len and path[root.len] == '/')));
}
pub fn canonicalDir(i: Instance, root: []const u8, path: []const u8) !?[]const u8 {
    const p = std.Io.Dir.cwd().realPathFileAlloc(i.r.io, path, i.r.a) catch return null;
    if (!contained(root, p)) return null;
    const st = std.Io.Dir.cwd().statFile(i.r.io, p, .{}) catch return null;
    return if (st.kind == .directory) p else null;
}
pub fn repositoryTree(i: Instance) ![]const u8 {
    if (i.config.repositories.root.len == 0) return i.r.fail("repositories.root is required", .{});
    // A new operator may have no source root yet. The tree is then empty, not an error.
    const root = try @import("instance.zig").canonicalFuture(i.r, try @import("instance.zig").resolvePath(i.r, i.root, i.config.repositories.root));
    const home = std.Io.Dir.cwd().realPathFileAlloc(i.r.io, i.r.env.get("HOME") orelse "", i.r.a) catch "";
    if (std.mem.eql(u8, root, home) or std.mem.eql(u8, root, "/")) return i.r.fail("repositories.root must be a dedicated repository tree, not HOME or filesystem root", .{});
    return root;
}
pub fn errorText(i: Instance, err: anyerror) []const u8 {
    const text = i.r.diagnostic orelse @import("errors.zig").reason(err);
    i.r.diagnostic = null;
    return text[0..@min(500, text.len)];
}
pub fn lines(i: Instance, text: []const u8) ![][]const u8 {
    var result: std.array_list.Managed([]const u8) = .init(i.r.a);
    var it = std.mem.splitScalar(u8, std.mem.trim(u8, text, "\r\n"), '\n');
    while (it.next()) |line| if (line.len > 0) {
        try result.append(line);
    };
    return result.items;
}
pub fn less(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}
pub fn directories(i: Instance, path: []const u8) ![][]const u8 {
    var dir = std.Io.Dir.cwd().openDir(i.r.io, path, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return err,
        else => return i.r.failPath("open", path, err),
    };
    defer dir.close(i.r.io);
    var it = dir.iterate();
    var result: std.array_list.Managed([]const u8) = .init(i.r.a);
    while (try it.next(i.r.io)) |entry| try result.append(try i.r.a.dupe(u8, entry.name));
    std.mem.sort([]const u8, result.items, {}, less);
    return result.items;
}
