// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Runtime = @import("runtime.zig").Runtime;
const instance = @import("instance.zig");
const process = @import("process.zig");
const detection = @import("detection.zig");
pub const Check = struct { name: []const u8, detail: []const u8 = "", fix: []const u8 = "", ok: bool = false, optional: bool = false };
const home_fix = "Review config/jeeves.json; see jeeves skill show instance-guide.";

pub const Entry = struct { status: []const u8, name: []const u8, detail: []const u8, optional: bool = false, fix: []const u8 = "" };
pub const Report = struct {
    entries: std.array_list.Managed(Entry),
    machine: bool,
    missing: bool = false,
};
fn emit(r: *Runtime, out: *std.Io.Writer, check: Check, report: *Report) !void {
    defer r.diagnostic = null;
    if (!check.ok and !check.optional) report.missing = true;
    if (report.machine) return report.entries.append(.{ .status = if (check.ok) "ok" else "missing", .name = check.name, .detail = check.detail, .optional = check.optional, .fix = if (check.ok) "" else check.fix });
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
    }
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
fn version(r: *Runtime, name: []const u8, tool: []const u8, fix: []const u8, optional: bool, probe: bool) !Check {
    var check: Check = .{ .name = name, .fix = fix, .optional = optional };
    const path = try process.lookPath(r, tool);
    std.Io.Dir.cwd().access(r.io, path, .{ .execute = true }) catch {
        check.detail = try std.mem.concat(r.a, u8, &.{ "executable not found: ", tool });
        return check;
    };
    if (!probe) {
        check.ok = true;
        check.detail = try std.mem.concat(r.a, u8, &.{ path, "; not selected (version not probed)" });
        return check;
    }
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

    check.ok = true;
    check.detail = try std.fmt.allocPrint(r.a, "{s} ({s})", .{ text[0 .. std.mem.indexOfScalar(u8, text, '\n') orelse text.len], path });
    return check;
}
fn homePath(i: instance.Instance, label: []const u8, path: []const u8, kind: std.Io.File.Kind) !Check {
    const full = try instance.resolvePath(i.r, i.root, path);
    const info = std.Io.Dir.cwd().statFile(i.r.io, full, .{}) catch null;
    return .{ .name = label, .detail = full, .ok = info != null and info.?.kind == kind, .fix = "Review the path and restore the intended home item." };
}

const RexHarness = struct {
    id: []const u8,
    items: []const struct { kind: []const u8, state: []const u8 },
};

fn rexLoaders(i: instance.Instance, out: *std.Io.Writer, diagnostics: *Report) !void {
    const path = try process.lookPath(i.r, i.config.tools.rex);
    const result = process.captureFor(i.r, ".", &.{ path, "skill", "status", "--json" }, 3, .limited(4096)) catch null;
    const LoaderReport = struct { harnesses: []const RexHarness };
    const report = if (result) |p| (if (p.term == .exited and p.term.exited == 0) i.r.json(LoaderReport, p.stdout) catch null else null) else null;
    for ([_][]const u8{ "claude", "pi", "agy" }) |agent| {
        if (!@import("agents.zig").usesProgram(i.config, agent)) continue;
        const current = current: {
            for (if (report) |data| data.harnesses else &.{}) |h| {
                if (!std.mem.eql(u8, h.id, agent)) continue;
                for (h.items) |item| if (std.mem.eql(u8, item.kind, "skill")) break :current std.mem.eql(u8, item.state, "current");
            }
            break :current false;
        };
        const entry: Entry = .{ .name = try std.fmt.allocPrint(i.r.a, "Rex skill loader for {s}", .{agent}), .optional = true, .status = if (current) "ok" else "warn", .detail = if (current) "current" else "not confirmed current. Read the guide without setup: rex skill show. To preview optional installation: rex skill setup --dry-run." };
        if (diagnostics.machine) try diagnostics.entries.append(entry) else try out.print("{s} {s} (optional): {s}\n", .{ entry.status, entry.name, entry.detail });
    }
}
fn selectionValue(r: *Runtime, configured: ?[]const u8, builtin: []const u8) ![]const u8 {
    const value = configured orelse return std.fmt.allocPrint(r.a, "{s} (built-in default)", .{builtin});
    if (value.len == 0) return "agent default (no argument)";
    return std.fmt.allocPrint(r.a, "{s} (configuration)", .{value});
}
pub fn run(r: *Runtime, home: ?[]const u8, machine: bool, out: *std.Io.Writer) !void {
    var report: Report = .{ .machine = machine, .entries = .init(r.a) };
    const selected = selectedHome(r, home) catch null;
    var check: Check = .{ .name = "home configuration", .fix = home_fix };
    if (r.diagnostic) |message| check.detail = message else if (selected) |i| {
        var fields: std.array_list.Managed([]const u8) = .init(r.a);
        const c = i.config;
        const ag = @import("agents.zig");
        inline for (.{ .{ "operator.name", c.operator.name }, .{ "log_dir", c.log_dir }, .{ "identity.session_id", c.identity.session_id }, .{ "tools.br", c.tools.br } }) |f| if (f[1].len == 0) {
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
    try emit(r, out, check, &report);
    if (selected) |home_instance| {
        for ([_][]const u8{ "AGENTS.md", "prompts/manager.md", "projects/INDEX.md", ".beads" }) |item| {
            try emit(r, out, try homePath(home_instance, item, item, if (std.mem.eql(u8, item, ".beads")) .directory else .file), &report);
        }
        const memory = home_instance.config.memory.skill_path;
        if (memory.len != 0) try emit(r, out, try homePath(home_instance, "memory.skill_path", memory, .file), &report);
    }
    var i = selected orelse instance.Instance{ .r = r, .root = ".", .config = .{}, .base_state = "", .main_actor = "", .main_name = "", .main_manager_tab = "" };
    inline for (@typeInfo(@TypeOf(i.config.tools)).@"struct".field_names) |field| if (@field(i.config.tools, field).len == 0) {
        @field(i.config.tools, field) = try process.lookPath(r, field);
    };
    try @import("agents.zig").resolve(r, &i.config);
    const agents = @import("agents.zig");
    for ([_][]const u8{ "manager", "deputy", "worker", "watchdog" }, [_]agents.Agent{ i.config.agents.manager, i.config.agents.deputy, i.config.agents.worker, i.config.agents.watchdog }) |role, agent| {
        try emit(r, out, .{ .name = try std.mem.concat(r.a, u8, &.{ role, " agent" }), .ok = true, .detail = try std.fmt.allocPrint(r.a, "{s}; executable: {s}; model: {s}; thinking: {s}", .{ agent.program, agents.executable(i.config, agent.program), try selectionValue(r, agent.model, agents.programModel(agent.program)), try selectionValue(r, agent.thinking, agents.programThinking(agent.program)) }) }, &report);
    }
    const host = @import("terminal_host.zig");
    const selected_terminal = (if (selected != null) host.selection(i) else host.detect(i)) catch null;
    check = .{ .name = "terminal backend", .fix = "Install Rex or Herdr, or resolve the selected home's terminal ownership before changing terminal.backend." };
    if (selected_terminal) |s| {
        check.ok = true;
        check.detail = try std.fmt.allocPrint(r.a, "{s}; {s}", .{ s.terminal.backend, s.reason });
    } else check.detail = r.diagnostic orelse "terminal selection failed";
    try emit(r, out, check, &report);
    if (selected_terminal) |s| {
        if (std.mem.eql(u8, s.terminal.backend, "herdr")) try emit(r, out, try version(r, "Herdr", "herdr", "Install Herdr 0.9.5 and expose its CLI on PATH: https://herdr.dev", false, true), &report) else {
            const cli = try version(r, "Rex", i.config.tools.rex, "Install Rex and enable its CLI: https://rex.so", false, true);
            try emit(r, out, cli, &report);
            if (cli.ok) try rexLoaders(i, out, &report);
        }
    }
    const jj = std.mem.eql(u8, try @import("vcs.zig").preferred(r, i.config.tools.jj), "jj");
    const Tool = struct { name: []const u8, path: []const u8, fix: []const u8, optional: bool = false };
    const tools = [_]Tool{
        .{ .name = "Pi", .path = i.config.tools.pi, .fix = "Install Pi: https://github.com/badlogic/pi-mono/tree/main/packages/coding-agent", .optional = !agents.usesProgram(i.config, "pi") },
        .{ .name = "Claude Code", .path = i.config.tools.claude, .fix = "Install Claude Code: https://code.claude.com/docs/en/setup", .optional = !agents.usesProgram(i.config, "claude") },
        .{ .name = "Antigravity (agy)", .path = i.config.tools.agy, .fix = "Install Antigravity CLI (agy): https://antigravity.google/docs/cli/reference.md", .optional = !agents.usesProgram(i.config, "agy") },
        .{ .name = "br", .path = i.config.tools.br, .fix = "Install beads_rust: https://github.com/Dicklesworthstone/beads_rust" },
        .{ .name = "jj", .path = i.config.tools.jj, .fix = "Install jj or Git: https://jj-vcs.github.io/jj/latest/install-and-setup/", .optional = !jj },
        .{ .name = "Git", .path = i.config.tools.git, .fix = "Install Git or jj: https://git-scm.com/downloads", .optional = jj },
        .{ .name = "SSH", .path = "ssh", .fix = "Install OpenSSH for remote operation: https://www.openssh.com", .optional = true },
        .{ .name = "rem", .path = "rem", .fix = "Install rem before enabling session learning; see jeeves skill show instance-guide.", .optional = true },
    };
    for (tools) |tool| try emit(r, out, try version(r, tool.name, tool.path, tool.fix, tool.optional, selected == null or !tool.optional or !(std.mem.eql(u8, tool.name, "Pi") or std.mem.eql(u8, tool.name, "Claude Code") or std.mem.eql(u8, tool.name, "Antigravity (agy)"))), &report);
    check = .{ .name = "login shell", .fix = "Restore the reported shell executable. For a SHELL source, set SHELL to your executable login shell." };
    if (detection.loginShell(r)) |shell| {
        check.ok = true;
        check.detail = try std.fmt.allocPrint(r.a, "{s}; source: {s}", .{ shell.path, shell.source });
    } else |err| check.detail = r.diagnostic orelse @import("errors.zig").reason(err);
    try emit(r, out, check, &report);
    for (try @import("doctor_permissions.zig").checks(r, selected)) |permission| try emit(r, out, permission, &report);
    try @import("plugins.zig").doctor(r, if (selected) |si| si.root else home, i.config.watch.interval_seconds orelse 600, out, &report);
    const message = "required prerequisites are missing or unusable";
    if (machine) {
        try std.json.Stringify.value(.{ .status = if (report.missing) "runtime_error" else "ok", .checks = report.entries.items, .message = if (report.missing) @as(?[]const u8, message) else null }, .{ .emit_null_optional_fields = false }, out);
        try out.writeByte('\n');
    }
    try out.flush();
    if (report.missing) {
        if (machine) return error.DiagnosticPrinted;
        return r.fail(message, .{});
    }
}
