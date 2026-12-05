// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const R = @import("runtime.zig").Runtime;
const m = @import("plugin_manifest.zig");
const release = @import("plugin_release.zig");
pub fn repository(input: []const u8) ?[]const u8 {
    const prefix = "https://github.com/";
    const path = if (std.mem.startsWith(u8, input, prefix)) input[prefix.len..] else input;
    const repo = if (std.mem.endsWith(u8, path, ".git")) path[0 .. path.len - 4] else path;
    if (!m.path(repo) or std.mem.count(u8, repo, "/") != 1 or std.mem.endsWith(u8, repo, ".tar.gz")) return null;
    return repo;
}
pub fn api(r: *R, repo: []const u8, endpoint: []const u8, limit: usize) ![]const u8 {
    const url = try std.fmt.allocPrint(r.a, "repos/{s}/{s}", .{ repo, endpoint });
    return release.fetch(r, try std.mem.concat(r.a, u8, &.{ "https://api.github.com/", url }), &.{ "api", "--hostname", "github.com", url }, limit);
}
pub fn commit(r: *R, repo: []const u8) ![]const u8 {
    const info = try std.json.parseFromSliceLeaky(struct { sha: []const u8 }, r.a, try api(r, repo, "commits/HEAD", 1024 * 1024), .{ .ignore_unknown_fields = true });
    if (!validCommit(info.sha)) return error.InvalidGitCommit;
    return info.sha;
}
pub fn validCommit(sha: []const u8) bool {
    if (sha.len != 40) return false;
    for (sha) |c| if (!std.ascii.isDigit(c) and !(c >= 'a' and c <= 'f')) return false;
    return true;
}
