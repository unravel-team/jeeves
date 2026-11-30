// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
pub const Stream = std.Io.net.Stream;
pub const limit = 256 * 1024;
pub const Request = struct {
    v: u8,
    op: enum { register, list, send, reply },
    token: []const u8 = "",
    session_id: []const u8 = "",
    name: []const u8 = "",
    cwd: []const u8 = "",
    kind: []const u8 = "",
    pid: i32 = 0,
    to: []const u8 = "",
    text: []const u8 = "",
    id: []const u8 = "",
    expectsReply: bool = false,
    noWake: bool = false,
};
pub fn address(i: Instance) !std.Io.net.UnixAddress {
    const path = try i.r.path(&.{ i.base_state, "intercom/broker.sock" });
    return std.Io.net.UnixAddress.init(path) catch i.r.fail("intercom socket path exceeds Unix domain socket limit: {s}", .{path});
}
pub fn write(stream: Stream, io: std.Io, bytes: []const u8) !void {
    if (bytes.len >= limit) return error.FrameTooLong;
    var buf: [4096]u8 = undefined;
    var w = stream.writer(io, &buf);
    try w.interface.writeAll(bytes);
    try w.interface.writeByte('\n');
    try w.interface.flush();
}
pub fn json(a: std.mem.Allocator, value: anytype) ![]const u8 {
    return std.json.Stringify.valueAlloc(a, value, .{ .emit_null_optional_fields = false });
}
/// Only the initial request and its response have a deadline. A registered
/// inbox may legitimately remain silent for the lifetime of an agent.
pub fn firstLine(reader: *std.Io.Reader, a: std.mem.Allocator, io: std.Io) ![]const u8 {
    const Race = union(enum) { data: anyerror![]const u8, timer: std.Io.Cancelable!void };
    var buf: [2]Race = undefined;
    var race = std.Io.Select(Race).init(io, &buf);
    defer race.cancelDiscard();
    try race.concurrent(.timer, std.Io.sleep, .{ io, .fromSeconds(5), .awake });
    try race.concurrent(.data, line, .{ reader, a });
    return switch (try race.await()) {
        .data => |data| data,
        .timer => |timer| {
            try timer;
            return error.Timeout;
        },
    };
}
pub fn line(reader: *std.Io.Reader, a: std.mem.Allocator) ![]const u8 {
    var w: std.Io.Writer.Allocating = .init(a);
    _ = try reader.streamDelimiterLimit(&w.writer, '\n', .limited(limit));
    if (try reader.takeByte() != '\n') return error.FrameTooLong;
    return w.written();
}
