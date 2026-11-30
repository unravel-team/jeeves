// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const Runtime = @import("runtime.zig").Runtime;
const process = @import("process.zig");

pub const LoginShell = struct { path: []const u8, source: []const u8 };
/// Account selection wins, even when that executable is unavailable.
/// The doctor/init layer owns the public diagnosis and installation callers.
pub fn loginShell(r: *Runtime) !LoginShell {
    var shell: []const u8 = "";
    var source: []const u8 = "";
    if (@import("builtin").os.tag == .macos) {
        if (std.c.getpwuid(std.c.getuid())) |account| {
            const username: []const u8 = if (account.name) |name| std.mem.span(name) else "";
            const account_record = try std.fs.path.join(r.a, &.{ "/Users", username });
            const old_diagnostic = r.diagnostic;
            const output = process.commandFor(r, ".", &.{ "dscl", ".", "-read", account_record, "UserShell" }, 3) catch null;
            r.diagnostic = old_diagnostic;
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

pub fn validateIntercomFiles(i: Instance) !void {
    for ([_][]const u8{ "broker/client.ts", "broker/spawn.ts", "config.ts", "../tsx/dist/loader.mjs" }) |name| {
        const path = try i.r.path(&.{ i.config.intercom.package_dir, name });
        const st = std.Io.Dir.cwd().statFile(i.r.io, path, .{}) catch return i.r.fail("installed pi-intercom client/tsx contract missing: {s}", .{name});
        if (st.kind != .file) return i.r.fail("installed pi-intercom client/tsx contract missing: {s}", .{name});
    }
}
pub fn validateIntercom(i: Instance) !void {
    if (i.config.identity.session_id.len == 0 or i.config.intercom.package_dir.len == 0 or i.config.tools.node.len == 0) return i.r.fail("identity.session_id, intercom.package_dir and tools.node are required for intercom", .{});
    try validateIntercomFiles(i);
}
pub fn detectIntercom(i: *Instance) !void {
    if (i.config.intercom.package_dir.len != 0) return;
    const r = i.r;
    const agent = r.env.get("PI_CODING_AGENT_DIR") orelse try r.path(&.{ r.env.get("HOME") orelse "", ".pi/agent" });
    var candidates: std.array_list.Managed([]const u8) = .init(r.a);
    try candidates.append(try r.path(&.{ agent, "npm/node_modules/pi-intercom" }));
    for ([_][]const u8{ i.config.tools.pi, i.config.tools.node }) |tool| {
        const resolved = std.Io.Dir.cwd().realPathFileAlloc(r.io, tool, r.a) catch continue;
        var dir = std.fs.path.dirname(resolved) orelse "/";
        for (0..5) |_| {
            try candidates.append(try r.path(&.{ dir, "node_modules/pi-intercom" }));
            try candidates.append(try r.path(&.{ dir, "lib/node_modules/pi-intercom" }));
            dir = std.fs.path.dirname(dir) orelse "/";
        }
    }
    const diagnostic = r.diagnostic;
    defer r.diagnostic = diagnostic;
    for (candidates.items) |candidate| {
        i.config.intercom.package_dir = candidate;
        validateIntercomFiles(i.*) catch continue;
        return;
    }
    i.config.intercom.package_dir = candidates.items[0];
}
