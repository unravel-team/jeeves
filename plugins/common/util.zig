// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
pub const rfc3339 = @import("rfc3339.zig");
pub const transcript = @import("transcript.zig");
pub const private_key = @import("private_key.zig");
pub const child = @import("child.zig");
pub const files = @import("files.zig");
pub fn lookPath(r: *Runtime, tool: []const u8) ![]const u8 {
    if (std.mem.indexOfScalar(u8, tool, '/') != null) return tool;
    var paths = std.mem.splitScalar(u8, r.env.get("PATH") orelse "", ':');
    while (paths.next()) |dir| {
        const candidate = try r.path(&.{ dir, tool });
        std.Io.Dir.cwd().access(r.io, candidate, .{ .execute = true }) catch continue;
        return candidate;
    }
    return tool;
}
pub const Runtime = struct {
    a: std.mem.Allocator,
    io: std.Io,
    env: *const std.process.Environ.Map,
    diagnostic: ?[]const u8 = null,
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
        r.diagnostic = try std.fmt.allocPrint(r.a, "{s} {s}: {s}", .{ operation, name, switch (err) {
            error.FileNotFound => "no such file or directory",
            error.NotDir => "not a directory",
            error.PermissionDenied, error.AccessDenied => "permission denied",
            else => @errorName(err),
        } });
        return error.Reported;
    }

    pub fn json(r: *Runtime, comptime T: type, bytes: []const u8) !T {
        return std.json.parseFromSliceLeaky(T, r.a, bytes, .{ .ignore_unknown_fields = true, .allocate = .alloc_always, .duplicate_field_behavior = .use_last });
    }
    pub fn realPath(r: *Runtime, name: []const u8) ![]const u8 {
        return std.Io.Dir.cwd().realPathFileAlloc(r.io, name, r.a) catch |err| return r.failPath("lstat", name, err);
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
};
fn expand(r: *Runtime, s: []const u8) ![]const u8 {
    if (std.mem.eql(u8, s, "~")) return r.env.get("HOME") orelse "";
    if (std.mem.startsWith(u8, s, "~/")) return r.path(&.{ r.env.get("HOME") orelse "", s[2..] });
    return s;
}
pub fn resolvePath(r: *Runtime, root: []const u8, s: []const u8) ![]const u8 {
    return r.path(&.{ root, try expand(r, s) });
}
pub fn canonicalFuture(r: *Runtime, path: []const u8) ![]const u8 {
    var ancestor = path;
    while (true) {
        const resolved = std.Io.Dir.cwd().realPathFileAlloc(r.io, ancestor, r.a) catch |err| switch (err) {
            error.FileNotFound => {
                const parent = std.fs.path.dirname(ancestor) orelse return err;
                if (std.mem.eql(u8, parent, ancestor)) return err;
                ancestor = parent;
                continue;
            },
            else => return r.failPath("lstat", ancestor, err),
        };
        return r.path(&.{ resolved, std.mem.trimStart(u8, path[ancestor.len..], "/") });
    }
}

pub fn flagShaped(arg: []const u8) bool {
    return arg.len > 1 and arg[0] == '-';
}
pub fn main(init: std.process.Init, comptime label: []const u8, comptime run: anytype) void {
    var r = Runtime{ .a = init.arena.allocator(), .io = init.io, .env = init.environ_map };
    const args = init.minimal.args.toSlice(r.a) catch std.process.exit(1);
    var buffer: [4096]u8 = undefined;
    var out = std.Io.File.Writer.initStreaming(.stdout(), init.io, &buffer);
    run(&r, args[1..], &out.interface) catch |err| {
        if (out.err) |cause| if (cause == error.BrokenPipe) return;
        const message = r.diagnostic orelse @errorName(err);
        var json_errors = false;
        for (args[1..]) |arg| {
            if (std.mem.eql(u8, arg, "--")) break;
            for ([_][]const u8{ "--json", "--json=true", "--json=1" }) |on| if (std.mem.eql(u8, arg, on)) {
                json_errors = true;
            };
            if (std.mem.eql(u8, arg, "--json=false") or std.mem.eql(u8, arg, "--json=0")) json_errors = false;
        }
        if (json_errors) {
            std.json.Stringify.value(.{ .status = if (err == error.Usage) "usage_error" else "runtime_error", .message = message }, .{}, &out.interface) catch std.process.exit(1);
            out.interface.writeByte('\n') catch std.process.exit(1);
            out.interface.flush() catch std.process.exit(1);
        } else std.debug.print(label ++ ": {s}\n", .{message});
        std.process.exit(if (err == error.Usage) 2 else 1);
    };
    out.interface.flush() catch {
        if (out.err) |cause| if (cause == error.BrokenPipe) return;
        std.process.exit(1);
    };
}
