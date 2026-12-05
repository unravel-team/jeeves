// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const R = @import("runtime.zig").Runtime;
pub const Scope = enum { user, project, local };
pub const precedence = [_]Scope{ .local, .project, .user };
pub fn key(r: *R, scope: Scope) ![]const u8 {
    var path = try r.realPath(".");
    const cwd = path;
    while (true) {
        for ([_][]const u8{ ".git", ".jj" }) |marker| {
            _ = std.Io.Dir.cwd().statFile(r.io, try r.path(&.{ path, marker }), .{ .follow_symlinks = false }) catch |err| switch (err) {
                error.FileNotFound => continue,
                else => return err,
            };
            break;
        } else {
            path = std.fs.path.dirname(path) orelse {
                path = cwd;
                break;
            };
            continue;
        }
        break;
    }
    return std.fmt.allocPrint(r.a, ".{s}-{s}", .{ @tagName(scope), &@import("skills.zig").hash(path) });
}
