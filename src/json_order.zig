// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const V = std.json.Value;

/// Go sorts map keys but preserves struct field order. Sort only this map;
/// nested records may have come from structs and retain their encoded order.
pub fn object(value: *V) void {
    if (value.* != .object) return;
    const Order = struct {
        keys: []const []const u8,
        pub fn lessThan(ctx: @This(), a: usize, b: usize) bool {
            return std.mem.lessThan(u8, ctx.keys[a], ctx.keys[b]);
        }
    };
    value.object.sort(Order{ .keys = value.object.keys() });
}

/// Unstructured decoded JSON corresponds to Go's map[string]any at every depth.
pub fn decoded(value: *V) void {
    switch (value.*) {
        .object => {
            for (value.object.values()) |*child| decoded(child);
            object(value);
        },
        .array => for (value.array.items) |*child| decoded(child),
        else => {},
    }
}

pub fn record(a: std.mem.Allocator, value: anytype) !V {
    const bytes = try std.json.Stringify.valueAlloc(a, value, .{});
    return (try std.json.parseFromSlice(V, a, bytes, .{ .allocate = .alloc_always })).value;
}
pub fn map(a: std.mem.Allocator, value: anytype) !V {
    var result = try record(a, value);
    object(&result);
    return result;
}
