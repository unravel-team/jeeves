// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Runtime = @import("runtime.zig").Runtime;

pub fn privateDir(r: *Runtime, path: []const u8) !void {
    _ = std.Io.Dir.cwd().createDirPathStatus(r.io, path, .fromMode(0o700)) catch |err| return r.failPath("mkdir", path, err);
}
pub fn lock(r: *Runtime, path: []const u8, wait: bool) !std.Io.File {
    return (try acquireLock(r, path, wait)) orelse return r.fail("another process holds {s}: resource temporarily unavailable", .{path});
}
/// Null means contention; path and lock errors keep their original diagnostics.
pub fn tryLock(r: *Runtime, path: []const u8) !?std.Io.File {
    return acquireLock(r, path, false);
}
fn acquireLock(r: *Runtime, path: []const u8, wait: bool) !?std.Io.File {
    try privateDir(r, std.fs.path.dirname(path) orelse ".");
    const f = std.Io.Dir.cwd().createFile(r.io, path, .{ .read = true, .truncate = false, .permissions = .fromMode(0o600) }) catch |err| return r.failPath("open", path, err);
    errdefer f.close(r.io);
    const acquired = if (wait) blk: {
        f.lock(r.io, .exclusive) catch |err| return r.failPath("flock", path, err);
        break :blk true;
    } else f.tryLock(r.io, .exclusive) catch |err| return r.failPath("flock", path, err);
    if (!acquired) {
        f.close(r.io);
        return null;
    }
    return f;
}
pub fn atomicBytes(r: *Runtime, path: []const u8, bytes: []const u8) !void {
    writeAtomic(r, path, bytes) catch |err| return r.failPath("write", path, err);
}
fn writeAtomic(r: *Runtime, path: []const u8, bytes: []const u8) !void {
    const parent = std.fs.path.dirname(path) orelse ".";
    try privateDir(r, parent);
    var dir = try std.Io.Dir.cwd().openDir(r.io, parent, .{});
    defer dir.close(r.io);
    var atomic = try dir.createFileAtomic(r.io, std.fs.path.basename(path), .{ .replace = true, .permissions = .fromMode(0o600) });
    defer atomic.deinit(r.io);
    try atomic.file.writeStreamingAll(r.io, bytes);
    try atomic.file.sync(r.io);
    try atomic.replace(r.io);
    // A durable rename also requires syncing the directory entry.
    try (std.Io.File{ .handle = dir.handle, .flags = .{ .nonblocking = false } }).sync(r.io);
}
pub fn atomicMap(r: *Runtime, path: []const u8, value: anytype) !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    try atomicJSON(r, path, try @import("json_order.zig").map(arena.allocator(), value));
}
pub fn atomicJSON(r: *Runtime, path: []const u8, value: anytype) !void {
    const a = std.heap.page_allocator;
    const bytes = try std.json.Stringify.valueAlloc(a, value, .{ .whitespace = .indent_2, .emit_null_optional_fields = false });
    defer a.free(bytes);
    const line = try std.mem.concat(a, u8, &.{ bytes, "\n" });
    defer a.free(line);
    try atomicBytes(r, path, line);
}
pub fn appendJSON(r: *Runtime, path: []const u8, value: anytype) !void {
    appendMap(r, path, value) catch |err| return r.failPath("write", path, err);
}
fn appendMap(r: *Runtime, path: []const u8, value: anytype) !void {
    try privateDir(r, std.fs.path.dirname(path) orelse ".");
    const f = try std.Io.Dir.cwd().createFile(r.io, path, .{ .truncate = false, .permissions = .fromMode(0o600) });
    defer f.close(r.io);
    const a = std.heap.page_allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const ordered = try @import("json_order.zig").map(arena.allocator(), value);
    const bytes = try std.json.Stringify.valueAlloc(a, ordered, .{ .emit_null_optional_fields = false });
    defer a.free(bytes);
    const line = try std.mem.concat(a, u8, &.{ bytes, "\n" });
    defer a.free(line);
    // std.Io's file options do not expose O_APPEND. Set it on the owned
    // descriptor so independent event writers cannot overwrite the same offset.
    const raw_flags = std.c.fcntl(f.handle, std.posix.F.GETFL);
    if (raw_flags < 0) return error.AppendFlagsFailed;
    var flags: std.posix.O = @bitCast(@as(u32, @intCast(raw_flags)));
    flags.APPEND = true;
    if (std.c.fcntl(f.handle, std.posix.F.SETFL, @as(u32, @bitCast(flags))) < 0) return error.AppendFlagsFailed;
    try f.writeStreamingAll(r.io, line);
}
