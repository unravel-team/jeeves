// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Runtime = @import("runtime.zig").Runtime;
const release = @import("release_info.zig");
const version = @import("build_options").version;

pub fn run(r: *Runtime, home: ?[]const u8, args: []const []const u8, out: *std.Io.Writer) !void {
    var target: ?[]const u8 = null;
    var json = false;
    var check = false;
    for (args) |arg| {
        if (!json and (std.mem.eql(u8, arg, "--json") or std.mem.eql(u8, arg, "--json=true"))) {
            json = true;
        } else if (!check and target == null and std.mem.eql(u8, arg, "--check")) {
            check = true;
        } else if (!check and target == null and release.isTag(arg)) {
            target = arg;
        } else return r.usage("usage: jeeves update [--check | vMAJOR.MINOR.PATCH] [--json]", .{});
    }
    var env = try release.childEnvironment(r.a, r.env);
    if (!check and target == null and !release.isVersion(version)) return r.fail("Unknown installed version. Give an exact release tag.", .{});
    const tag = target orelse release.latest(r.a, r.io, &env, 30, !json) catch return r.fail("Cannot find the latest release. For private access, run gh auth login.", .{});
    const install = !check and (target != null or release.order(tag, version) == .gt);
    if (install) {
        const path = try r.realPath(try std.process.executablePathAlloc(r.io, r.a));
        if (!std.mem.eql(u8, std.fs.path.basename(path), "jeeves")) return r.fail("The running executable must be named jeeves.", .{});
        try env.put("BINDIR", std.fs.path.dirname(path) orelse return error.InvalidPath);
        const argv = &.{ "/bin/sh", "-c", release.installer, "install.sh", tag };
        if (json) {
            try env.put("JEEVES_INSTALL_QUIET", "1");
            const result = try std.process.run(r.a, r.io, .{ .argv = argv, .environ_map = &env, .stdout_limit = .limited(4096), .stderr_limit = .limited(65536) });
            if (!result.term.success()) return r.fail("{s}", .{std.mem.trim(u8, result.stderr, " \r\n\t")});
            if (result.stderr.len > 0) try std.Io.File.stderr().writeStreamingAll(r.io, result.stderr);
        } else {
            var child = try std.process.spawn(r.io, .{ .argv = argv, .environ_map = &env, .stdin = .ignore, .stdout = .{ .file = .stderr() } });
            defer child.kill(r.io);
            if (!(try child.wait(r.io)).success()) return r.fail("Installer failed. See the diagnostic above.", .{});
        }
    }
    // The running image embeds the old Lua sources. Only the new binary can install its bundle.
    if (install and r.env.get("JEEVES_HOST") == null) {
        if (try @import("instance.zig").selectedHome(r, home)) |i| {
            const exe = try r.path(&.{ env.get("BINDIR").?, "jeeves" });
            var child = try std.process.spawn(r.io, .{ .argv = &.{ exe, "init", "--home", i.root }, .environ_map = r.env, .stdin = .ignore, .stdout = .{ .file = .stderr() } });
            defer child.kill(r.io);
            if (!(try child.wait(r.io)).success()) return r.fail("Installed jeeves, but Rex refresh failed. Run jeeves init.", .{});
        } else try std.Io.File.stderr().writeStreamingAll(r.io, "Rex refresh skipped: no home selected. Run jeeves init.\n");
    }
    const notes = if (install) release.notes(r.a, r.io, &env, tag, !json) catch null else null;
    if (json) {
        try std.json.Stringify.value(.{ .status = "ok", .current = version, .target = tag, .installed = install, .release_notes = notes }, .{}, out);
        try out.writeByte('\n');
    } else {
        try out.print("Current: {s}\nRelease: {s}\n{s}\n", .{ version, tag, if (install) "Installed jeeves." else "Nothing installed." });
        if (notes) |body| try out.print("\nRelease notes ({s}):\n{s}\n", .{ tag, body });
    }
}
