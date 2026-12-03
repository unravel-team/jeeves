// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
pub const Context = struct {
    r: *@import("runtime.zig").Runtime,
    root: []const u8,
    pub fn command(i: Context, tool: []const u8, args: []const []const u8) ![]const u8 {
        return @import("process.zig").command(i.r, i.root, try std.mem.concat(i.r.a, []const u8, &.{ &.{tool}, args }));
    }
};
pub fn exists(i: Context, path: []const u8) bool {
    _ = std.Io.Dir.cwd().statFile(i.r.io, path, .{}) catch return false;
    return true;
}
pub fn useJJ(i: Context, repo: []const u8) !bool {
    const st = std.Io.Dir.cwd().statFile(i.r.io, try i.r.path(&.{ repo, ".jj" }), .{}) catch return false;
    if (st.kind != .directory) return false;
    std.Io.Dir.cwd().access(i.r.io, try @import("process.zig").lookPath(i.r, "jj"), .{ .execute = true }) catch return false;
    return true;
}
pub fn gitRead(i: Context, repo: []const u8, args: []const []const u8) ![]const u8 {
    return i.command("git", try std.mem.concat(i.r.a, []const u8, &.{ &.{ "--no-optional-locks", "-c", "core.fsmonitor=false", "-C", repo }, args }));
}
pub fn contained(root: []const u8, path: []const u8) bool {
    return std.mem.eql(u8, root, path) or (std.mem.startsWith(u8, path, root) and (std.mem.eql(u8, root, "/") or (path.len > root.len and path[root.len] == '/')));
}
