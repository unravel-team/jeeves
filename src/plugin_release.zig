// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const R = @import("runtime.zig").Runtime;
const m = @import("plugin_manifest.zig");
const eq = m.eq;
const catalog = .{ .{ "spring_cleaning", "1.0.0" }, .{ "session_learning", "1.0.0" } };
pub fn official(id: []const u8) ?[]const u8 {
    inline for (catalog) |row| if (eq(id, row[0])) return "unravel-team/jeeves@" ++ row[0] ++ "-v" ++ row[1];
    return null;
}
pub const Release = struct {
    repo: []const u8,
    tag: []const u8,
    id: []const u8,
    version: []const u8,
    fn asset(rel: Release, r: *R, platform: []const u8) ![]const u8 {
        return std.fmt.allocPrint(r.a, "{s}-{s}-{s}.tar.gz", .{ rel.id, rel.version, platform });
    }
};
fn repository(src: []const u8) bool {
    return m.path(src) and std.mem.count(u8, src, "/") == 1;
}
pub fn parse(src: []const u8) ?Release {
    const at = std.mem.indexOfScalar(u8, src, '@') orelse return null;
    if (!repository(src[0..at])) return null;
    const tag = src[at + 1 ..];
    const split = std.mem.indexOf(u8, tag, "-v") orelse return null;
    const id = tag[0..split];
    const ver = tag[split + 2 ..];
    if (!m.name(id, true) or !m.version(ver)) return null;
    return .{ .repo = src[0..at], .tag = tag, .id = id, .version = ver };
}
fn fetch(r: *R, url: []const u8, gh_args: []const []const u8, limit: usize) ![]const u8 {
    // Public curl never reads credentials. A configured token selects gh directly.
    if (r.env.get("GH_TOKEN") == null and r.env.get("GITHUB_TOKEN") == null) {
        var env = std.process.Environ.Map.init(r.a);
        const result = try @import("child.zig").runCaptured(r.a, r.io, .{ .argv = &.{ "/usr/bin/curl", "-q", "--fail", "--silent", "--location", "--proto", "=https", "--proto-redir", "=https", "--max-time", "90", "--", url }, .environ_map = &env, .stdout_limit = .limited(limit), .stderr_limit = .limited(4096) });
        if (result.term.success()) return result.stdout;
    }
    var paths = std.mem.splitScalar(u8, r.env.get("PATH") orelse "", ':');
    while (paths.next()) |dir| {
        if (!std.fs.path.isAbsolute(dir)) continue;
        const gh = try r.path(&.{ dir, "gh" });
        std.Io.Dir.cwd().access(r.io, gh, .{ .execute = true }) catch continue;
        const result = try @import("process.zig").captureBounded(r, r.env.get("HOME").?, try std.mem.concat(r.a, []const u8, &.{ &.{gh}, gh_args }), 90, .limited(limit));
        if (result.term.success()) return result.stdout;
        break;
    }
    return r.fail("cannot read GitHub release: {s}; check the release and gh access", .{url});
}
pub fn resolve(r: *R, src: []const u8) ![]const u8 {
    if (official(src)) |s| return s;
    if (parse(src) != null or !repository(src) or std.mem.endsWith(u8, src, ".tar.gz")) return src;
    var choices: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
    for (1..101) |page| {
        const api = try std.fmt.allocPrint(r.a, "repos/{s}/releases?per_page=50&page={d}", .{ src, page });
        const bytes = try fetch(r, try std.mem.concat(r.a, u8, &.{ "https://api.github.com/", api }), &.{ "api", "--hostname", "github.com", api }, 8 * 1024 * 1024);
        const rows = try std.json.parseFromSliceLeaky([]const struct { tag_name: []const u8, draft: bool, prerelease: bool, assets: []const struct { name: []const u8 } }, r.a, bytes, .{ .ignore_unknown_fields = true });
        for (rows) |row| {
            if (row.draft or row.prerelease) continue;
            const locator = try std.mem.concat(r.a, u8, &.{ src, "@", row.tag_name });
            const rel = parse(locator) orelse continue;
            const needed = try rel.asset(r, "darwin_arm64");
            const generic = try rel.asset(r, "any");
            var sums = false;
            var tar = false;
            for (row.assets) |a| {
                sums = sums or eq(a.name, "SHA256SUMS");
                tar = tar or eq(a.name, needed) or eq(a.name, generic);
            }
            if (!sums or !tar) continue;
            const slot = try choices.getOrPut(r.a, rel.id);
            if (!slot.found_existing or m.newer(rel.version, parse(slot.value_ptr.*).?.version)) slot.value_ptr.* = locator;
        }
        if (rows.len < 50) break;
        if (page == 100) return r.fail("too many releases; specify OWNER/REPO@TAG", .{});
    }
    return switch (choices.count()) {
        0 => r.fail("no compatible plugin release in {s}", .{src}),
        1 => choices.values()[0],
        else => r.fail("multiple plugin IDs; choose one: {s}", .{try std.mem.join(r.a, ", ", choices.values())}),
    };
}
fn assetBytes(r: *R, rel: Release, name: []const u8, limit: usize) ![]const u8 {
    const url = try std.fmt.allocPrint(r.a, "https://github.com/{s}/releases/download/{s}/{s}", .{ rel.repo, rel.tag, name });
    return fetch(r, url, &.{ "release", "download", rel.tag, "--repo", try std.mem.concat(r.a, u8, &.{ "github.com/", rel.repo }), "--pattern", name, "--output", "-" }, limit);
}
pub fn download(r: *R, rel: Release, limit: usize) ![]const u8 {
    const names = [2][]const u8{ try rel.asset(r, "darwin_arm64"), try rel.asset(r, "any") };
    const sums = try assetBytes(r, rel, "SHA256SUMS", m.limit);
    if (!std.mem.endsWith(u8, sums, "\n")) return error.InvalidSHA256SUMS;
    var lines = std.mem.splitScalar(u8, sums[0 .. sums.len - 1], '\n');
    var expected: [2]?[]const u8 = .{ null, null };
    while (lines.next()) |line| {
        if (line.len <= 66 or !@import("plugin_store.zig").digest(line[0..64]) or !eq(line[64..66], "  ") or !m.path(line[66..]) or std.mem.indexOfScalar(u8, line[66..], '/') != null) return error.InvalidSHA256SUMS;
        for (names, &expected) |name, *slot| if (eq(line[66..], name)) {
            if (slot.* != null) return error.InvalidSHA256SUMS;
            slot.* = line[0..64];
        };
    }
    const index: usize = if (expected[0] != null) 0 else 1;
    const asset = names[index];
    const digest = expected[index] orelse return error.ReleaseAssetUnavailable;
    const bytes = try assetBytes(r, rel, asset, limit);
    if (!eq(&@import("skills.zig").hash(bytes), digest)) return r.fail("release archive differs from SHA256SUMS", .{});
    return bytes;
}
