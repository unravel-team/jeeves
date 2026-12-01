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

// The helper writes protocol data to stdout and progress to stderr. Keep the
// lookup deadline and size bound without buffering the user's progress stream.
fn lookup(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, mode: []const u8, seconds: i64, limit: usize, progress: bool) ![]const u8 {
    const timeout: std.Io.Timeout = .{ .deadline = .fromNow(io, .{ .clock = .awake, .raw = .fromSeconds(seconds) }) };
    var child = try std.process.spawn(io, .{
        .argv = &.{ "/bin/sh", "-c", installer, "install.sh", mode },
        .environ_map = env,
        .stdin = .ignore,
        .stdout = .pipe,
        .stderr = if (progress) .inherit else .ignore,
    });
    defer child.kill(io);
    var output: std.Io.Writer.Allocating = .init(a);
    var buf: [4096]u8 = undefined;
    while (true) {
        const read = try io.operateTimeout(.{ .file_read_streaming = .{ .file = child.stdout.?, .data = &.{&buf} } }, timeout);
        const n = read.file_read_streaming catch |err| switch (err) {
            error.EndOfStream => break,
            else => |e| return e,
        };
        if (output.written().len + n > limit) return error.StreamTooLong;
        try output.writer.writeAll(buf[0..n]);
    }
    if (!(try child.wait(io)).success()) return error.ReleaseNotFound;
    return output.written();
}

pub fn notes(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, tag: []const u8, progress: bool) !?[]const u8 {
    const mode = try std.fmt.allocPrint(a, "--metadata={s}", .{tag});
    const bytes = try lookup(a, io, env, mode, 10, 2 * 1024 * 1024, progress);
    const metadata = try std.json.parseFromSliceLeaky(struct { body: ?[]const u8 = null }, a, bytes, .{ .ignore_unknown_fields = true });
    const body = std.mem.trim(u8, metadata.body orelse return null, &std.ascii.whitespace);
    return if (body.len == 0) null else body;
}

pub fn latest(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, seconds: i64, progress: bool) ![]const u8 {
    const bytes = try lookup(a, io, env, "--latest", seconds, 256, progress);
    const tag = std.mem.trim(u8, bytes, " \r\n\t");
    if (!isTag(tag)) return error.ReleaseNotFound;
    return tag;
}
