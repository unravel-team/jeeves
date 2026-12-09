// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const Runtime = @import("runtime.zig").Runtime;
const process = @import("process.zig");

pub const LoginShell = struct { path: []const u8, source: []const u8 };
pub const Shell = enum { sh, bash, zsh, fish, dash, ksh, csh, tcsh };
pub fn shellProgram(program: []const u8) ?Shell {
    const base = std.mem.trimStart(u8, std.fs.path.basename(program), "-");
    return std.meta.stringToEnum(Shell, base);
}

/// Account selection wins, even when that executable is unavailable.
/// The doctor/init layer owns the public diagnosis and installation callers.
pub fn loginShell(r: *Runtime) !LoginShell {
    var shell: []const u8 = "";
    var source: []const u8 = "";
    if (@import("builtin").os.tag == .macos) {
        if (std.c.getpwuid(std.c.getuid())) |account| {
            const username: []const u8 = if (account.name) |name| std.mem.span(name) else "";
            const account_record = try std.fs.path.join(r.a, &.{ "/Users", username });
            const guard = r.guardDiagnostic();
            defer guard.deinit();
            const output = process.commandFor(r, ".", &.{ "dscl", ".", "-read", account_record, "UserShell" }, 3) catch null;
            if (output) |bytes| {
                var fields = std.mem.tokenizeAny(u8, bytes, " \t\r\n");
                const key = fields.next() orelse "";
                const value = fields.next() orelse "";
                if (std.mem.eql(u8, key, "UserShell:") and std.fs.path.isAbsolute(value) and fields.next() == null) {
                    shell = value;
                    source = "macOS account (dscl)";
                }
            }
        }
    }
    if (shell.len == 0) {
        shell = r.env.get("SHELL") orelse "";
        source = "SHELL";
    }
    if (shell.len == 0) {
        shell = "/bin/sh";
        source = "/bin/sh default";
    }
    if (!std.fs.path.isAbsolute(shell)) return r.fail("login shell must be an absolute executable path", .{});
    std.Io.Dir.cwd().access(r.io, shell, .{ .execute = true }) catch |err| return r.failPath("access", shell, err);
    return .{ .path = shell, .source = source };
}

pub fn validateIntercom(i: Instance) !void {
    if (i.config.identity.session_id.len == 0) return i.r.fail("identity.session_id is required for intercom", .{});
}
