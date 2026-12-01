// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
pub const installer = @import("build_options").installer;

pub fn isTag(tag: []const u8) bool {
    return tag.len > 0 and tag[0] == 'v' and isVersion(tag[1..]);
}

pub fn isVersion(version: []const u8) bool {
    var parts = std.mem.splitScalar(u8, version, '.');
    for (0..3) |_| {
        const part = parts.next() orelse return false;
        if (part.len == 0 or (part.len > 1 and part[0] == '0')) return false;
        for (part) |c| if (!std.ascii.isDigit(c)) return false;
    }
    return parts.next() == null;
}

/// Compare validated release numbers without an integer size limit.
pub fn order(tag: []const u8, version: []const u8) std.math.Order {
    var available = std.mem.splitScalar(u8, tag[1..], '.');
    var installed = std.mem.splitScalar(u8, version, '.');
    while (available.next()) |a| {
        const b = installed.next().?;
        const length = std.math.order(a.len, b.len);
        if (length != .eq) return length;
        const digits = std.mem.order(u8, a, b);
        if (digits != .eq) return digits;
    }
    return .eq;
}

pub fn childEnvironment(a: std.mem.Allocator, env: *const std.process.Environ.Map) !std.process.Environ.Map {
    var child: std.process.Environ.Map = .init(a);
    // The helper needs GitHub credentials, never memory-store credentials.
    for ([_][]const u8{ "PATH", "HOME", "TMPDIR", "XDG_CONFIG_HOME", "GH_CONFIG_DIR", "JEEVES_REPO", "GH_TOKEN", "GITHUB_TOKEN" }) |key| {
        if (env.get(key)) |value| try child.put(key, value);
    }
    try child.put("GH_HOST", "github.com");
    try child.put("GH_PROMPT_DISABLED", "1");
    return child;
}

pub fn notes(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, tag: []const u8) !?[]const u8 {
    const mode = try std.fmt.allocPrint(a, "--metadata={s}", .{tag});
    const result = try std.process.run(a, io, .{
        .argv = &.{ "/bin/sh", "-c", installer, "install.sh", mode },
        .environ_map = env,
        .timeout = .{ .deadline = .fromNow(io, .{ .clock = .awake, .raw = .fromSeconds(10) }) },
        .stdout_limit = .limited(2 * 1024 * 1024),
        .stderr_limit = .limited(4096),
    });
    if (!result.term.success()) return null;
    const metadata = try std.json.parseFromSliceLeaky(struct { body: ?[]const u8 = null }, a, result.stdout, .{ .ignore_unknown_fields = true });
    const body = std.mem.trim(u8, metadata.body orelse return null, &std.ascii.whitespace);
    return if (body.len == 0) null else body;
}

pub fn latest(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, seconds: i64) ![]const u8 {
    const result = try std.process.run(a, io, .{
        .argv = &.{ "/bin/sh", "-c", installer, "install.sh", "--latest" },
        .environ_map = env,
        .timeout = .{ .deadline = .fromNow(io, .{ .clock = .awake, .raw = .fromSeconds(seconds) }) },
        .stdout_limit = .limited(256),
        .stderr_limit = .limited(4096),
    });
    const tag = std.mem.trim(u8, result.stdout, " \r\n\t");
    if (!result.term.success() or !isTag(tag)) return error.ReleaseNotFound;
    return tag;
}
