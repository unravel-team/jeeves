// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Runtime = @import("runtime.zig").Runtime;
const process = @import("process.zig");

pub const Destination = struct {
    host: []const u8,
    binary: []const u8,
    home: []const u8,
    shell: []const u8,
    ssh: []const u8,
};
fn env(r: *Runtime, key: []const u8, default: []const u8) []const u8 {
    const v = r.env.get(key) orelse return default;
    return if (v.len == 0) default else v;
}
pub fn destination(r: *Runtime, home: ?[]const u8) !Destination {
    const d: Destination = .{ .host = env(r, "JEEVES_HOST", ""), .binary = env(r, "JEEVES_REMOTE_BIN", ""), .home = home orelse env(r, "JEEVES_HOME", ""), .shell = env(r, "JEEVES_REMOTE_SHELL", "sh"), .ssh = env(r, "JEEVES_SSH", "ssh") };
    if (d.host.len == 0 or d.binary.len == 0 or d.home.len == 0) return r.fail("remote mode requires JEEVES_HOST, JEEVES_REMOTE_BIN and --home or JEEVES_HOME", .{});
    if (d.host[0] == '-' or std.mem.indexOfAny(u8, d.host, "\r\n\x00") != null) return r.fail("invalid JEEVES_HOST", .{});
    if (!std.fs.path.isAbsolute(d.binary) or !std.fs.path.isAbsolute(d.home)) return r.fail("remote binary and Jeeves home must be absolute remote-host paths", .{});
    if (!std.mem.eql(u8, d.shell, "fish") and !std.mem.eql(u8, d.shell, "sh")) return r.fail("JEEVES_REMOTE_SHELL must name the existing login shell: fish or sh", .{});
    return d;
}
pub fn callerRelative(r: *Runtime) ![]const u8 {
    const home = try r.realPath(r.env.get("HOME") orelse return r.fail("HOME is required", .{}));
    const cwd = try std.process.currentPathAlloc(r.io, r.a);
    const relative = try std.fs.path.relativeAlloc(r.a, cwd, r.env, home, cwd);
    if (relative.len == 0 or std.mem.eql(u8, relative, ".") or std.mem.eql(u8, relative, "..") or std.mem.startsWith(u8, relative, "../")) return "";
    return relative;
}
pub fn mapCwd(r: *Runtime, relative: []const u8) ![]const u8 {
    if (relative.len == 0) return "";
    var parts = std.mem.splitScalar(u8, relative, '/');
    while (parts.next()) |part| if (std.mem.eql(u8, part, "..")) return r.fail("remote cwd must not traverse parent directories", .{});
    const clean = try std.fs.path.resolve(r.a, &.{ "/", relative });
    if (std.fs.path.isAbsolute(relative) or std.mem.eql(u8, clean, "/")) return r.fail("remote cwd must be a path below HOME", .{});
    return r.path(&.{ r.env.get("HOME") orelse return r.fail("HOME is required", .{}), relative });
}
fn forwardInput(r: *Runtime, d: Destination, args: []const []const u8, input: ?std.Io.File, json_out: ?*std.Io.Writer) !void {
    var argv: std.array_list.Managed([]const u8) = .init(r.a);
    try argv.appendSlice(&.{ "env", "JEEVES_HOST=", "JEEVES_FORWARDED=1", d.binary, "--home", d.home });
    if (r.color.enabled) try argv.append("--color=always");
    try argv.appendSlice(args);
    if (args.len != 0 and std.mem.eql(u8, args[0], "new")) try argv.appendSlice(&.{ "--caller-home-relative", try callerRelative(r) });
    if (args.len != 0 and (std.mem.eql(u8, args[0], "tasks") or std.mem.eql(u8, args[0], "status"))) {
        var has_width = false;
        var json = false;
        for (args[1..]) |arg| {
            has_width = has_width or std.mem.eql(u8, arg, "--width") or std.mem.startsWith(u8, arg, "--width=");
            json = json or std.mem.eql(u8, arg, "--json") or std.mem.eql(u8, arg, "--json=true");
        }
        if (!has_width and !json) try argv.appendSlice(&.{ "--width", try std.fmt.allocPrint(r.a, "{d}", .{@import("terminal.zig").stdoutWidth()}) });
    }
    var command: std.Io.Writer.Allocating = .init(r.a);
    for (argv.items, 0..) |word, n| {
        if (std.mem.indexOfScalar(u8, word, 0) != null) return r.fail("remote arguments cannot contain NUL", .{});
        if (n != 0) try command.writer.writeByte(' ');
        const template = @import("template.zig");
        try command.writer.writeAll(if (std.mem.eql(u8, d.shell, "sh")) try template.shellQuote(r, word) else try template.fishQuote(r, word));
    }
    var environ = try process.cleanEnv(r);
    const ssh_args = &.{ d.ssh, "--", d.host, command.written() };
    if (json_out) |out| {
        var body: ?[]const u8 = null;
        if (args.len > 0 and std.mem.eql(u8, args[0], "report")) {
            const options = try @import("cli.zig").parse(r, args);
            if (options.report_action == .pending or options.report_action == .ack) {
                if (env(r, "JEEVES_DEPUTY", "").len != 0) return r.fail("Only the main manager may review replies", .{});
                for (@import("worker_intercom.zig").keys) |key| if (env(r, key, "").len != 0) return r.fail("Only the main manager may review replies", .{});
            }
            if (options.report_action == .reply) body = try @import("operator_replies.zig").input(r);
        }
        const result = @import("util").child.runCapturedInput(r.a, r.io, .{ .argv = ssh_args, .environ_map = &environ, .stdout_limit = .unlimited, .stderr_limit = .unlimited }, body) catch |err| return r.fail("SSH transport failed: {s}; no local fallback", .{@import("errors.zig").reason(err)});
        const code = switch (result.term) {
            .exited => |code| code,
            else => 255,
        };
        if (code == 0) return out.writeAll(result.stdout);
        if (code == 255 and body != null) return r.fail("unavailable: SSH disconnected; reply outcome unknown. Reload before retrying", .{});
        if (code == 255) return r.fail("SSH transport failed: exit status 255: {s}; no local fallback", .{result.stderr});
        const failure = std.json.parseFromSlice(struct { status: []const u8, message: []const u8 }, r.a, result.stdout, .{ .ignore_unknown_fields = true }) catch
            return r.fail("remote command failed: exit status {d}: {s}; no local fallback", .{ code, result.stderr });
        if (body != null and ((code == 2 and std.mem.eql(u8, failure.value.status, "usage_error")) or (code == 1 and std.mem.eql(u8, failure.value.status, "runtime_error")))) {
            try out.writeAll(result.stdout);
            try out.flush();
            return if (code == 2) error.RemoteUsagePrinted else error.DiagnosticPrinted;
        }
        if (code == 2 and std.mem.eql(u8, failure.value.status, "usage_error")) return r.usage("{s}", .{failure.value.message});
        return r.fail("{s}", .{failure.value.message});
    }
    const term = @import("transport.zig").runStreams(r, ssh_args, null, &environ, input, false) catch |err| {
        return r.fail("remote command failed: {s}; no local fallback; inspect remote effects and ledger before retrying; do not blindly duplicate a filing", .{r.diagnostic orelse @import("errors.zig").reason(err)});
    };
    const code = switch (term) {
        .exited => |code| code,
        else => 255,
    };
    if (code == 0) return;
    const message = "remote command failed: exit status {d}; no local fallback; inspect remote effects and ledger before retrying; do not blindly duplicate a filing";
    return if (code == 2) r.usage(message, .{code}) else r.fail(message, .{code});
}

pub fn intake(r: *Runtime, d: Destination, req: @import("intake.zig").Request) !void {
    const body = try std.json.Stringify.valueAlloc(r.a, .{ .request = req, .relative_cwd = try callerRelative(r), .host = try @import("intake.zig").hostname(r), .provenance = try @import("intake.zig").provenance(r) }, .{});
    const temp = try @import("intake_editor.zig").temporary(r);
    defer std.Io.Dir.cwd().deleteFile(r.io, temp.path) catch {};
    temp.file.writeStreamingAll(r.io, body) catch |err| {
        temp.file.close(r.io);
        return r.failPath("write", temp.path, err);
    };
    temp.file.close(r.io);
    const input = std.Io.Dir.cwd().openFile(r.io, temp.path, .{}) catch |err| return r.failPath("open", temp.path, err);
    defer input.close(r.io);
    try forwardInput(r, d, &.{ "intake", "--request-stdin" }, input, null);
}

/// Route before command parsing: the remote executable owns the command vocabulary.
pub fn route(r: *Runtime, original: []const []const u8, out: *std.Io.Writer) !bool {
    const remote = env(r, "JEEVES_HOST", "").len != 0;
    if ((!remote and env(r, "JEEVES_FORWARDED", "").len == 0) or original.len == 0) return false;
    var args = original;
    var home: ?[]const u8 = null;
    if (std.mem.eql(u8, args[0], "--home")) {
        if (args.len < 3 or @import("cli.zig").flagShaped(args[1])) return r.usage("--home requires a path and command", .{});
        home = args[1];
        args = args[2..];
    } else if (std.mem.startsWith(u8, args[0], "--home=")) {
        home = args[0][7..];
        args = args[1..];
    }
    if (args.len == 0) return r.usage("a command is required", .{});
    if (@import("cli.zig").helpCommand(original) == .plugin) return false;
    if (std.mem.eql(u8, args[0], "init") and @import("cli.zig").helpCommand(original) == null) return r.fail("init and Rex assets require a local command; clear JEEVES_HOST", .{});
    const asset = std.mem.eql(u8, args[0], "skill") or std.mem.eql(u8, args[0], "prompt");
    if (std.mem.eql(u8, args[0], "plugin") or (asset and args.len >= 3 and !@import("cli.zig").flagShaped(args[2]) and std.mem.indexOfScalar(u8, args[2], '/') != null)) return r.fail("plugin operations require local invocation; no local fallback", .{});
    if (!remote or @import("cli.zig").helpCommand(original) != null) return false;
    if (std.mem.eql(u8, args[0], "help")) return false;
    if (args.len == 1 and (std.mem.eql(u8, args[0], "--help") or std.mem.eql(u8, args[0], "-h") or std.mem.eql(u8, args[0], "--version") or std.mem.eql(u8, args[0], "version") or std.mem.eql(u8, args[0], "help"))) return false;
    if (std.mem.eql(u8, args[0], "update")) return false;
    if (std.mem.eql(u8, args[0], "skill")) {
        if (home != null) return r.fail("skill commands are local only; clear JEEVES_HOST before rendering a local --home", .{});
        return false;
    }
    if (std.mem.eql(u8, args[0], "intake")) return false;
    if (std.mem.eql(u8, args[0], "intercom") or std.mem.eql(u8, args[0], "events")) {
        for (@import("worker_intercom.zig").keys) |key| {
            if (env(r, key, "").len != 0) return r.fail("worker intercom and events must run on the owner host; use /usr/bin/env -u JEEVES_HOST with the local Jeeves command", .{});
        }
    }
    try forwardInput(r, try destination(r, home), args, null, if (@import("cli.zig").wantsJson(args)) out else null);
    return true;
}
