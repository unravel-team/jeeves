// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Runtime = @import("runtime.zig").Runtime;
const instance = @import("instance.zig");
const process = @import("process.zig");
const detection = @import("detection.zig");
pub const Check = struct { name: []const u8, detail: []const u8 = "", fix: []const u8 = "", ok: bool = false, optional: bool = false };
const home_fix = "Review config/jeeves.json; see jeeves skill show instance-guide.";

fn emit(r: *Runtime, out: *std.Io.Writer, check: Check, missing: *bool) !void {
    try out.print("{s} {s}{s}: ", .{ if (check.ok) "ok" else "missing", check.name, if (check.optional) " (optional)" else "" });
    var words = std.mem.tokenizeAny(u8, check.detail, " \t\r\n");
    var first = true;
    while (words.next()) |word| {
        if (!first) try out.writeByte(' ');
        first = false;
        try out.writeAll(word);
    }
    try out.writeByte('\n');
    if (!check.ok) {
        try out.print("  Fix: {s}\n", .{check.fix});
        if (!check.optional) missing.* = true;
    }
    r.diagnostic = null;
}
fn selectedHome(r: *Runtime, home: ?[]const u8) !?instance.Instance {
    if (home == null and r.env.get("JEEVES_HOME") == null) {
        var path: []const u8 = try std.process.currentPathAlloc(r.io, r.a);
        while (true) {
            if (@import("vcs.zig").exists(.{ .r = r, .root = path, .config = .{}, .base_state = "", .main_actor = "", .main_name = "", .main_manager_tab = "" }, try r.path(&.{ path, "config/jeeves.json" }))) break;
            const parent = std.fs.path.dirname(path) orelse path;
            if (std.mem.eql(u8, parent, path)) {
                _ = std.Io.Dir.cwd().statFile(r.io, try r.path(&.{ r.env.get("HOME") orelse "", "jeeves" }), .{ .follow_symlinks = false }) catch |err| switch (err) {
                    error.FileNotFound => return null,
                    else => return err,
                };
                break;
            }
            path = parent;
        }
    }
    return try instance.resolve(r, home);
}
fn version(r: *Runtime, name: []const u8, tool: []const u8, fix: []const u8, optional: bool) !Check {
    var check: Check = .{ .name = name, .fix = fix, .optional = optional };
    const path = try process.lookPath(r, tool);
    std.Io.Dir.cwd().access(r.io, path, .{ .execute = true }) catch {
        check.detail = try std.mem.concat(r.a, u8, &.{ "executable not found: ", tool });
        return check;
    };
    const arg = if (std.mem.eql(u8, name, "Rex")) "version" else if (std.mem.eql(u8, name, "SSH")) "-V" else "--version";
    const result = process.captureFor(r, ".", &.{ path, arg }, 3, .limited(4096)) catch {
        check.detail = try std.mem.concat(r.a, u8, &.{ "version probe failed: ", path });
        return check;
    };
    if (result.term != .exited or result.term.exited != 0) {
        check.detail = try std.mem.concat(r.a, u8, &.{ "version probe failed: ", path });
        return check;
    }
    const text = std.mem.trim(u8, try std.mem.concat(r.a, u8, &.{ result.stdout, result.stderr }), " \t\r\n");
    if (text.len == 0) {
        check.detail = try std.mem.concat(r.a, u8, &.{ "version probe returned no version: ", path });
        return check;
    }
    if (std.mem.eql(u8, name, "Node")) {
        const digits = if (text[0] == 'v') text[1..] else text;
        var parts = std.mem.splitScalar(u8, digits, '.');
        const major = std.fmt.parseInt(u64, parts.next() orelse "", 10) catch 0;
        const minor = std.fmt.parseInt(u64, parts.next() orelse "", 10) catch 0;
        const patch = parts.next() orelse "";
        if (major == 0 or patch.len == 0 or !std.ascii.isDigit(patch[0])) {
            check.detail = "unrecognized Node version";
            return check;
        }
        if (major < 20 or (major == 20 and minor < 6)) {
            check.detail = try std.mem.concat(r.a, u8, &.{ "unsupported ", text, "; need Node >=20.6 for --import" });
            return check;
        }
    }
    check.ok = true;
    check.detail = try std.fmt.allocPrint(r.a, "{s} ({s})", .{ text[0 .. std.mem.indexOfScalar(u8, text, '\n') orelse text.len], path });
    return check;
}
fn selectionValue(r: *Runtime, configured: ?[]const u8, builtin: []const u8) ![]const u8 {
    const value = configured orelse return std.fmt.allocPrint(r.a, "{s} (built-in default)", .{builtin});
    if (value.len == 0) return "agent default (no argument)";
    return std.fmt.allocPrint(r.a, "{s} (configuration)", .{value});
}
fn package(r: *Runtime, name: []const u8, root: []const u8, files: []const []const u8) !Check {
    var check: Check = .{ .name = name, .fix = "Install pi-intercom with its sibling tsx dependency: https://www.npmjs.com/package/pi-intercom" };
    if (root.len == 0) {
        check.detail = "package not found in the Pi installation";
        return check;
    }
    for (files) |file| {
        const path = try r.path(&.{ root, file });
        const st = std.Io.Dir.cwd().statFile(r.io, path, .{}) catch null;
        if (st == null or st.?.kind != .file) {
            check.detail = try std.mem.concat(r.a, u8, &.{ "missing regular file: ", file });
            return check;
        }
        var f = std.Io.Dir.cwd().openFile(r.io, path, .{}) catch {
            check.detail = try std.mem.concat(r.a, u8, &.{ "unreadable ", file });
            return check;
        };
        f.close(r.io);
    }
    const bytes = (try r.read(try r.path(&.{ root, "package.json" }))) orelse "";
    const manifest = r.json(struct { name: []const u8 = "", version: []const u8 = "" }, bytes) catch null;
    const want = if (std.mem.eql(u8, name, "tsx loader")) "tsx" else name;
    if (bytes.len > 65536 or manifest == null or manifest.?.version.len == 0 or !std.mem.eql(u8, manifest.?.name, want)) {
        check.detail = "invalid package.json name or version";
        return check;
    }
    check.ok = true;
    check.detail = try std.fmt.allocPrint(r.a, "{s} ({s})", .{ manifest.?.version, root });
    return check;
}
pub fn run(r: *Runtime, home: ?[]const u8, args: []const []const u8, out: *std.Io.Writer) !void {
    if (args.len != 0) return r.fail("usage: jeeves [--home PATH] doctor", .{});
    var missing = false;
    const selected = selectedHome(r, home) catch null;
    var check: Check = .{ .name = "home configuration", .fix = home_fix };
    if (r.diagnostic) |message| check.detail = message else if (selected) |i| {
        var fields: std.array_list.Managed([]const u8) = .init(r.a);
        const c = i.config;
        const ag = @import("agents.zig");
        inline for (.{ .{ "operator.name", c.operator.name }, .{ "log_dir", c.log_dir }, .{ "identity.session_id", c.identity.session_id }, .{ "tools.br", c.tools.br }, .{ "tools.node", c.tools.node }, .{ "intercom.package_dir", c.intercom.package_dir } }) |f| if (f[1].len == 0) {
            try fields.append(f[0]);
        };
        if (ag.usesProgram(c, "claude") and c.tools.claude.len == 0) try fields.append("tools.claude");
        if (ag.usesProgram(c, "pi") and c.tools.pi.len == 0) try fields.append("tools.pi");
        if (ag.usesProgram(c, "agy") and c.tools.agy.len == 0) try fields.append("tools.agy");
        check.ok = fields.items.len == 0;
        check.detail = if (check.ok) "valid configuration" else try std.mem.concat(r.a, u8, &.{ "required fields: ", try std.mem.join(r.a, ", ", fields.items) });
    } else {
        check.ok = true;
        check.optional = true;
        check.detail = "no home selected; installation checks only";
    }
    try emit(r, out, check, &missing);
    var i = selected orelse instance.Instance{ .r = r, .root = ".", .config = .{}, .base_state = "", .main_actor = "", .main_name = "", .main_manager_tab = "" };
    inline for (@typeInfo(@TypeOf(i.config.tools)).@"struct".field_names) |field| if (@field(i.config.tools, field).len == 0) {
        @field(i.config.tools, field) = try process.lookPath(r, field);
    };
    try @import("agents.zig").resolve(r, &i.config);
    const agents = @import("agents.zig");
    for ([_][]const u8{ "manager", "deputy", "worker", "watchdog" }, [_]agents.Agent{ i.config.agents.manager, i.config.agents.deputy, i.config.agents.worker, i.config.agents.watchdog }) |role, agent| {
        try emit(r, out, .{ .name = try std.mem.concat(r.a, u8, &.{ role, " agent" }), .ok = true, .detail = try std.fmt.allocPrint(r.a, "{s}; executable: {s}; model: {s}; thinking: {s}", .{ agent.program, agents.executable(i.config, agent.program), try selectionValue(r, agent.model, agents.programModel(agent.program)), try selectionValue(r, agent.thinking, agents.programThinking(agent.program)) }) }, &missing);
    }
    const host = @import("terminal_host.zig");
    const selected_terminal = (if (selected != null) host.selection(i) else host.detect(i)) catch null;
    check = .{ .name = "terminal backend", .fix = "Install Rex or Herdr, or resolve the selected home's terminal ownership before changing terminal.backend." };
    if (selected_terminal) |s| {
        check.ok = true;
        check.detail = try std.fmt.allocPrint(r.a, "{s}; {s}", .{ s.terminal.backend, s.reason });
    } else check.detail = r.diagnostic orelse "terminal selection failed";
    try emit(r, out, check, &missing);
    if (selected_terminal) |s| {
        if (std.mem.eql(u8, s.terminal.backend, "herdr")) try emit(r, out, try version(r, "Herdr", "herdr", "Install Herdr 0.9.5 and expose its CLI on PATH: https://herdr.dev", false), &missing) else try emit(r, out, try version(r, "Rex", i.config.tools.rex, "Install Rex and enable its CLI: https://rex.so", false), &missing);
    }
    const jj = std.mem.eql(u8, try @import("vcs.zig").preferred(r, i.config.tools.jj), "jj");
    const Tool = struct { name: []const u8, path: []const u8, fix: []const u8, optional: bool = false };
    const tools = [_]Tool{
        .{ .name = "Pi", .path = i.config.tools.pi, .fix = "Install Pi: https://github.com/badlogic/pi-mono/tree/main/packages/coding-agent", .optional = !agents.usesProgram(i.config, "pi") },
        .{ .name = "Claude Code", .path = i.config.tools.claude, .fix = "Install Claude Code: https://code.claude.com/docs/en/setup", .optional = !agents.usesProgram(i.config, "claude") },
        .{ .name = "Antigravity (agy)", .path = i.config.tools.agy, .fix = "Install Antigravity CLI (agy): https://antigravity.google/docs/cli/reference.md", .optional = !agents.usesProgram(i.config, "agy") },
        .{ .name = "br", .path = i.config.tools.br, .fix = "Install beads_rust: https://github.com/Dicklesworthstone/beads_rust" },
        .{ .name = "jj", .path = i.config.tools.jj, .fix = "Install jj or Git: https://jj-vcs.github.io/jj/latest/install-and-setup/", .optional = !jj },
        .{ .name = "Node", .path = i.config.tools.node, .fix = "Install Node.js >=20.6: https://nodejs.org/en/download" },
        .{ .name = "Git", .path = i.config.tools.git, .fix = "Install Git or jj: https://git-scm.com/downloads", .optional = jj },
        .{ .name = "SSH", .path = "ssh", .fix = "Install OpenSSH for remote operation: https://www.openssh.com", .optional = true },
        .{ .name = "rem", .path = "rem", .fix = "Install rem before enabling session learning; see jeeves skill show instance-guide.", .optional = true },
    };
    for (tools) |tool| try emit(r, out, try version(r, tool.name, tool.path, tool.fix, tool.optional), &missing);
    check = .{ .name = "login shell", .fix = "Restore the reported shell executable. For a SHELL source, set SHELL to your executable login shell." };
    if (detection.loginShell(r)) |shell| {
        check.ok = true;
        check.detail = try std.fmt.allocPrint(r.a, "{s}; source: {s}", .{ shell.path, shell.source });
    } else |err| check.detail = r.diagnostic orelse @import("errors.zig").reason(err);
    try emit(r, out, check, &missing);
    try detection.detectIntercom(&i);
    try emit(r, out, try package(r, "pi-intercom", i.config.intercom.package_dir, &.{ "package.json", "broker/client.ts", "broker/spawn.ts", "config.ts" }), &missing);
    const loader = if (i.config.intercom.package_dir.len == 0) "" else try r.path(&.{ i.config.intercom.package_dir, "../tsx" });
    try emit(r, out, try package(r, "tsx loader", loader, &.{ "package.json", "dist/loader.mjs" }), &missing);
    for (try @import("doctor_permissions.zig").checks(r, selected)) |permission| try emit(r, out, permission, &missing);
    try out.flush();
    if (missing) {
        r.exit_code = 1;
        return r.fail("required prerequisites are missing or unusable", .{});
    }
}
