// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
pub fn validName(s: []const u8) bool {
    if (s.len == 0 or s.len > 64 or !std.ascii.isLower(s[0])) return false;
    for (s) |c| if (!std.ascii.isLower(c) and !std.ascii.isDigit(c) and c != '_' and c != '-') return false;
    return true;
}
pub fn less(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}
pub fn hash(bytes: []const u8) [64]u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    return std.fmt.bytesToHex(digest, .lower);
}
pub const Context = struct {
    r: *@import("util").Runtime,
    root: []const u8,
    pub fn command(i: Context, tool: []const u8, args: []const []const u8) ![]const u8 {
        const result = try std.process.run(i.r.a, i.r.io, .{ .argv = try std.mem.concat(i.r.a, []const u8, &.{ &.{tool}, args }), .cwd = .{ .path = i.root }, .environ_map = i.r.env, .stdout_limit = .limited(4 * 1024 * 1024), .stderr_limit = .limited(65536) });
        if (!result.term.success()) return i.r.fail("{s} failed: {s}", .{ tool, result.stderr });
        return result.stdout;
    }
};
pub fn exists(i: Context, path: []const u8) bool {
    _ = std.Io.Dir.cwd().statFile(i.r.io, path, .{}) catch return false;
    return true;
}
pub fn useJJ(i: Context, repo: []const u8) !bool {
    const st = std.Io.Dir.cwd().statFile(i.r.io, try i.r.path(&.{ repo, ".jj" }), .{}) catch return false;
    if (st.kind != .directory) return false;
    std.Io.Dir.cwd().access(i.r.io, try @import("util").lookPath(i.r, "jj"), .{ .execute = true }) catch return false;
    return true;
}
pub fn gitRead(i: Context, repo: []const u8, args: []const []const u8) ![]const u8 {
    return i.command("git", try std.mem.concat(i.r.a, []const u8, &.{ &.{ "--no-optional-locks", "-c", "core.fsmonitor=false", "-C", repo }, args }));
}
pub fn contained(root: []const u8, path: []const u8) bool {
    return std.mem.eql(u8, root, path) or (std.mem.startsWith(u8, path, root) and (std.mem.eql(u8, root, "/") or (path.len > root.len and path[root.len] == '/')));
}
