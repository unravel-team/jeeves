// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");

// External tools (br, rex) may emit explicit JSON null for omitted string/array fields.
// Stripping null object entries lets Zig struct field defaults apply cleanly.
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

/// Preserves and restores a Runtime's diagnostic across recoverable probes so a
/// caught internal failure can never leak a stale diagnostic onto a later error.
pub const DiagnosticGuard = struct {
    r: *Runtime,
    saved: ?[]const u8,
    pub fn deinit(self: DiagnosticGuard) void {
        self.r.diagnostic = self.saved;
    }
};

pub const Timer = struct {
    started_at: f64,
    tick: std.Io.Timestamp,

    pub fn start(io: std.Io) Timer {
        return .{ .started_at = @as(f64, @floatFromInt(std.Io.Timestamp.now(io, .real).nanoseconds)) / 1e9, .tick = .now(io, .boot) };
    }

    pub fn elapsed(t: Timer, io: std.Io) i64 {
        return t.tick.durationTo(.now(io, .boot)).toMilliseconds();
    }
};

/// One command owns an arena. Domain results and diagnostics live until exit.
pub const Runtime = struct {
    color: @import("color.zig").Palette = .{},
    error_color: @import("color.zig").Palette = .{},
    json_output: ?bool = null,
    a: std.mem.Allocator,
    io: std.Io,
    env: *const std.process.Environ.Map,
    diagnostic: ?[]const u8 = null,
    prelude: ?[]const u8 = null,
    command_timer: ?Timer = null,
    report_timing: bool = false,

    pub fn guardDiagnostic(r: *Runtime) DiagnosticGuard {
        const saved = r.diagnostic;
        r.diagnostic = null;
        return .{ .r = r, .saved = saved };
    }
    pub fn takeDiagnostic(r: *Runtime, err: anyerror) []const u8 {
        const text = r.diagnostic orelse @import("errors.zig").reason(err);
        r.diagnostic = null;
        return text;
    }
    pub fn usage(r: *Runtime, comptime format: []const u8, args: anytype) error{ Usage, OutOfMemory } {
        r.diagnostic = try std.fmt.allocPrint(r.a, format, args);
        return error.Usage;
    }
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
            return (try std.json.parseFromSlice(T, r.a, bytes, options)).value;
        }
        var value = (try std.json.parseFromSlice(std.json.Value, r.a, bytes, options)).value;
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
