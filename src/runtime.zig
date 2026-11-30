// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");

// Go's decoder leaves scalar/struct fields at their zero value for JSON null.
// Here the corresponding Zig field defaults supply those zero values.
fn omitNullFields(value: *std.json.Value) void {
    switch (value.*) {
        .object => |*object| {
            var n: usize = 0;
            while (n < object.count()) {
                if (object.values()[n] == .null) {
                    object.orderedRemoveAt(n);
                } else {
                    omitNullFields(&object.values()[n]);
                    n += 1;
                }
            }
        },
        .array => |*array| for (array.items) |*item| omitNullFields(item),
        else => {},
    }
}

// encoding/json folds ASCII field names and the two non-ASCII runes that
// share an ASCII Unicode simple-fold class (long s and Kelvin sign).
fn foldedEqual(key: []const u8, name: []const u8) bool {
    var it = (std.unicode.Utf8View.init(key) catch return false).iterator();
    var n: usize = 0;
    while (it.nextCodepoint()) |rune| {
        if (n == name.len) return false;
        const c = switch (rune) {
            0x17f => 's',
            0x212a => 'k',
            else => if (rune < 128) std.ascii.toLower(@intCast(rune)) else return false,
        };
        if (c != std.ascii.toLower(name[n])) return false;
        n += 1;
    }
    return n == name.len;
}
fn foldFields(comptime T: type, a: std.mem.Allocator, value: *std.json.Value) !void {
    switch (@typeInfo(T)) {
        .optional => |o| try foldFields(o.child, a, value),
        .pointer => |p| if (p.size == .slice and p.child != u8 and value.* == .array) {
            for (value.array.items) |*item| try foldFields(p.child, a, item);
        },
        .@"struct" => {
            if (value.* != .object) return;
            var object: std.json.ObjectMap = .{};
            for (value.object.keys(), value.object.values()) |key, raw| {
                var canonical = key;
                var exact = false;
                inline for (@typeInfo(T).@"struct".field_names) |name| {
                    if (std.mem.eql(u8, key, name)) exact = true;
                }
                if (!exact) inline for (@typeInfo(T).@"struct".field_names) |name| {
                    if (foldedEqual(key, name)) canonical = name;
                };
                var child = raw;
                inline for (@typeInfo(T).@"struct".field_names, @typeInfo(T).@"struct".field_types) |name, Field| {
                    if (std.mem.eql(u8, canonical, name)) try foldFields(Field, a, &child);
                }
                try object.put(a, canonical, child);
            }
            value.* = .{ .object = object };
        },
        else => {},
    }
}

/// One command owns an arena. Domain results and diagnostics live until exit.
pub const Runtime = struct {
    a: std.mem.Allocator,
    io: std.Io,
    env: *const std.process.Environ.Map,
    exit_code: u8 = 2,
    child_exit_code: u8 = 2,
    diagnostic: ?[]const u8 = null,
    prelude: ?[]const u8 = null,

    pub fn fail(r: *Runtime, comptime format: []const u8, args: anytype) error{ Reported, OutOfMemory } {
        r.diagnostic = try std.fmt.allocPrint(r.a, format, args);
        return error.Reported;
    }
    pub fn failPath(r: *Runtime, operation: []const u8, name: []const u8, err: anyerror) error{ Reported, OutOfMemory } {
        if (err == error.Reported) return error.Reported;
        r.diagnostic = try r.pathError(operation, name, err);
        return error.Reported;
    }
    pub fn pathError(r: *Runtime, operation: []const u8, name: []const u8, err: anyerror) ![]const u8 {
        var cause = err;
        // std.Io folds ENOTDIR into FileNotFound in some filesystem calls.
        // Recover the distinction without changing the requested operation.
        if (err == error.FileNotFound) {
            var parent = std.fs.path.dirname(name);
            while (parent) |p| {
                const stat = std.Io.Dir.cwd().statFile(r.io, p, .{}) catch {
                    const next = std.fs.path.dirname(p);
                    if (next == null or std.mem.eql(u8, p, next.?)) break;
                    parent = next;
                    continue;
                };
                if (stat.kind != .directory) cause = error.NotDir;
                break;
            }
        }
        return @import("errors.zig").path(r.a, operation, name, cause);
    }
    pub fn readRequired(r: *Runtime, name: []const u8) ![]const u8 {
        return (try r.read(name)) orelse return r.failPath("open", name, error.FileNotFound);
    }
    pub fn realPath(r: *Runtime, name: []const u8) ![]const u8 {
        return std.Io.Dir.cwd().realPathFileAlloc(r.io, name, r.a) catch |err| return r.failPath("lstat", name, err);
    }
    pub fn json(r: *Runtime, comptime T: type, bytes: []const u8) !T {
        const options: std.json.ParseOptions = .{ .ignore_unknown_fields = true, .allocate = .alloc_always, .duplicate_field_behavior = .use_last };
        if (T == std.json.Value) {
            var value = (try std.json.parseFromSlice(T, r.a, bytes, options)).value;
            @import("json_order.zig").decoded(&value);
            return value;
        }
        var value = (try std.json.parseFromSlice(std.json.Value, r.a, bytes, options)).value;
        try foldFields(T, r.a, &value);
        omitNullFields(&value);
        return (try std.json.parseFromValue(T, r.a, value, options)).value;
    }
    pub fn path(r: *Runtime, parts: []const []const u8) ![]const u8 {
        return std.fs.path.resolve(r.a, parts);
    }
    pub fn read(r: *Runtime, path_: []const u8) !?[]const u8 {
        return std.Io.Dir.cwd().readFileAlloc(r.io, path_, r.a, .unlimited) catch |err| switch (err) {
            error.FileNotFound => null,
            else => return r.failPath("open", path_, err),
        };
    }
    pub fn now(r: *Runtime) f64 {
        return @as(f64, @floatFromInt(std.Io.Timestamp.now(r.io, .real).nanoseconds)) / 1e9;
    }
};
