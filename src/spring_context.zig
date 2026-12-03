// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
pub const Context = struct { r: *@import("runtime.zig").Runtime, root: []const u8 };
const V = std.json.Value;
pub fn value(i: Context, v: anytype) !V {
    const bytes = try std.json.Stringify.valueAlloc(i.r.a, v, .{});
    return (try std.json.parseFromSlice(V, i.r.a, bytes, .{ .allocate = .alloc_always })).value;
}
pub fn put(i: Context, row: *V, key: []const u8, v: anytype) !void {
    try row.object.put(i.r.a, key, try value(i, v));
}

pub fn repositoryTree(i: Context) ![]const u8 {
    const path = i.r.env.get("JEEVES_REPO_ROOT") orelse return "";
    const root = try i.r.realPath(path);
    const home = try i.r.realPath(i.r.env.get("HOME") orelse return error.MissingHome);
    if (std.mem.eql(u8, root, home) or std.mem.eql(u8, root, "/")) return i.r.fail("JEEVES_REPO_ROOT must be a dedicated repository tree", .{});
    return root;
}
pub fn less(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}
pub fn directories(i: Context, path: []const u8) ![][]const u8 {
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
