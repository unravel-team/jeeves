// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Str = []const u8;
const Instance = @import("instance.zig").Instance;
const eql = std.mem.eql;
const Dir = std.Io.Dir;
const Runtime = @import("runtime.zig").Runtime;
pub const limit = 16 * 1024 * 1024;
pub fn digest(r: *Runtime, data: Str) !Str {
    return r.a.dupe(u8, &@import("skills.zig").hash(data));
}
pub fn key(r: *Runtime, parts: []const Str) !Str {
    var sha = std.crypto.hash.sha2.Sha256.init(.{});
    for (parts) |p| {
        var size: [8]u8 = undefined;
        std.mem.writeInt(u64, &size, p.len, .big);
        sha.update(&size);
        sha.update(p);
    }
    return r.a.dupe(u8, &std.fmt.bytesToHex(sha.finalResult(), .lower));
}
pub fn validate(path: Str) !void {
    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |p| if (p.len == 0 or eql(u8, p, ".") or eql(u8, p, "..") or std.mem.indexOfScalar(u8, p, 0) != null) return error.UnsafePath;
}
pub fn directory(r: *Runtime, root: Str, relative: Str) !Dir {
    var d = try Dir.cwd().openDir(r.io, root, .{ .follow_symlinks = false, .iterate = true });
    errdefer d.close(r.io);
    if (relative.len != 0) {
        try validate(relative);
        var it = std.mem.splitScalar(u8, relative, '/');
        while (it.next()) |part| {
            const child = try d.openDir(r.io, part, .{ .iterate = true, .follow_symlinks = false });
            d.close(r.io);
            d = child;
        }
    }
    return d;
}
pub fn readAt(r: *Runtime, d: Dir, name: Str) !Str {
    const stat = try d.statFile(r.io, name, .{ .follow_symlinks = false });
    if (stat.kind != .file or stat.nlink != 1) return error.UnsafePath;
    if (stat.size > limit) return r.fail("invalid: file exceeds 16 MiB limit", .{});
    const f = try d.openFile(r.io, name, .{ .follow_symlinks = false, .allow_directory = false });
    defer f.close(r.io);
    const actual = try f.stat(r.io);
    if (actual.kind != .file or actual.nlink != 1 or actual.inode != stat.inode) return error.UnsafePath;
    var buf: [4096]u8 = undefined;
    var reader = f.reader(r.io, &buf);
    return reader.interface.allocRemaining(r.a, .limited(limit));
}
pub fn read(r: *Runtime, root: Str, path: Str) !Str {
    try validate(path);
    var d = try directory(r, root, std.fs.path.dirname(path) orelse "");
    defer d.close(r.io);
    return readAt(r, d, std.fs.path.basename(path));
}
pub fn document(i: Instance, path: Str) !?Str {
    const bytes = read(i.r, i.root, path) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return i.r.fail("invalid: cannot read regular report file (check symlinks): {s}", .{path}),
    };
    if (!std.unicode.utf8ValidateSlice(bytes) or std.mem.indexOfScalar(u8, bytes, 0) != null) return i.r.fail("invalid: expected UTF-8 text in {s}", .{path});
    return bytes;
}
