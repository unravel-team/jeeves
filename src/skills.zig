// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Runtime = @import("runtime.zig").Runtime;
const Instance = @import("instance.zig").Instance;
const template = @import("template.zig");
const state = @import("state.zig");
const names = [_][]const u8{ "tell-jeeves", "housekeeping", "local-changes", "spring-clean" };

const vcs = @import("vcs.zig");
pub fn toolCommand(i: Instance) ![]const u8 {
    return std.fmt.allocPrint(i.r.a, "{s} --home {s}", .{ try template.shellQuote(i.r, try std.process.executablePathAlloc(i.r.io, i.r.a)), try template.shellQuote(i.r, i.root) });
}
pub fn skill(r: *Runtime, name: []const u8, instance: ?Instance) ![]const u8 {
    var source: ?[]const u8 = null;
    inline for (names) |n| if (std.mem.eql(u8, name, n)) {
        source = @embedFile("assets/" ++ n ++ ".md");
    };
    if (source == null) return r.fail("unknown skill {s}", .{try std.json.Stringify.valueAlloc(r.a, name, .{})});
    var data: std.StringHashMap([]const u8) = .init(r.a);
    const keys = [_][]const u8{ "Operator", "Context", "Command", "Repositories", "SessionLabel", "ManagerTab" };
    const vals = [_][]const u8{ "the operator", "Select a Jeeves home explicitly with --home PATH, or JEEVES_HOME, or a cwd marker. Never infer it from this skill's installation directory.", "jeeves --home HOME", "the configured repositories.root tree", "the coordination group label", "the manager tab label" };
    for (keys, vals) |k, v| try data.put(k, v);
    try data.put("Terminal", "the selected terminal host");
    try data.put("TerminalGuide", "Use the selected backend skill (Rex or Herdr) and exact recorded server scope; never assume a UI-focused target.");
    const v = try vcs.preferred(r, if (instance) |i| i.config.tools.jj else "jj");
    try data.put("VCS", v);
    try data.put("HistoryRules", vcs.history(v));
    if (instance) |i| {
        if (i.config.operator.name.len == 0) return r.fail("operator.name is required", .{});
        try data.put("Terminal", @import("terminal_host.zig").name(i));
        try data.put("TerminalGuide", @import("terminal_host.zig").guide(i));
        try data.put("Operator", i.config.operator.name);
        try data.put("Context", try std.fmt.allocPrint(r.a, "Selected Jeeves home: {s}. Coordinator: {s}.", .{ i.root, i.config.identity.name }));
        try data.put("Command", try toolCommand(i));
        try data.put("SessionLabel", i.config.rex.session_label);
        try data.put("ManagerTab", i.main_manager_tab);
        if (!std.mem.eql(u8, name, "tell-jeeves")) {
            if (i.config.repositories.root.len == 0) return r.fail("repositories.root is required", .{});
            try data.put("Repositories", try @import("instance.zig").resolvePath(r, i.root, i.config.repositories.root));
        }
    }
    return template.render(r, source.?, data);
}
pub fn workerBrief(i: Instance) ![]const u8 {
    const r = i.r;
    if (i.config.operator.name.len == 0 or i.config.tools.br.len == 0) return r.fail("operator.name and tools.br are required", .{});
    var data: std.StringHashMap([]const u8) = .init(r.a);
    const v = try vcs.preferred(r, i.config.tools.jj);
    const memory = if (i.config.memory.skill_path.len == 0) "" else try std.fmt.allocPrint(r.a, " Read the memory skill at {s}. Follow its instructions without changing persona or credentials.", .{try @import("instance.zig").resolvePath(r, i.root, i.config.memory.skill_path)});
    const keys = [_][]const u8{ "VCS", "HistoryRules", "State", "Name", "Br", "Instance", "Memory", "Operator" };
    const vals = [_][]const u8{ v, vcs.history(v), i.config.state_dir, i.config.identity.name, try template.shellQuote(r, i.config.tools.br), i.root, memory, i.config.operator.name };
    for (keys, vals) |k, value| try data.put(k, value);
    try data.put("Terminal", @import("terminal_host.zig").name(i));
    try data.put("TerminalGuide", @import("terminal_host.zig").guide(i));
    const command = try toolCommand(i);
    try data.put("Command", if (std.mem.eql(u8, i.config.agents.worker.program, "claude")) try std.mem.concat(r.a, u8, &.{ "/usr/bin/env -u JEEVES_HOST ", command }) else command);
    try data.put("WorkerProgram", i.config.agents.worker.program);
    try data.put("WorkerCommand", try @import("agents.zig").workerCommand(i));
    return template.render(r, @embedFile("assets/worker-brief.md"), data);
}
pub fn hash(bytes: []const u8) [64]u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    return std.fmt.bytesToHex(digest, .lower);
}
fn setupOne(r: *Runtime, target: []const u8, owner: []const u8, name: []const u8, content: []const u8) !void {
    const asset = try r.path(&.{ owner, &hash(content), name });
    const link = try r.path(&.{ target, name });
    const st = std.Io.Dir.cwd().statFile(r.io, link, .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => null,
        else => return err,
    };
    if (st) |s| {
        if (s.kind != .sym_link) return r.fail("unrelated skill destination: {s}", .{link});
        var buffer: [std.fs.max_path_bytes]u8 = undefined;
        const len = std.Io.Dir.cwd().readLink(r.io, link, &buffer) catch |err| return r.failPath("readlink", link, err);
        const old = try r.path(&.{ target, buffer[0..len] });
        const parent = std.fs.path.dirname(old) orelse "";
        if (!std.mem.eql(u8, std.fs.path.dirname(parent) orelse "", owner) or !std.mem.eql(u8, std.fs.path.basename(old), name)) return r.fail("unrelated skill link: {s}", .{link});
        const prior = (try r.read(try r.path(&.{ old, "SKILL.md" }))) orelse return r.fail("cannot verify managed skill: {s}", .{old});
        if (!std.mem.eql(u8, std.fs.path.basename(parent), &hash(prior))) return r.fail("managed skill was modified: {s}", .{old});
    }
    const path = try r.path(&.{ asset, "SKILL.md" });
    if (try r.read(path)) |prior| {
        if (!std.mem.eql(u8, prior, content)) return r.fail("managed skill was modified: {s}", .{path});
    } else try state.atomicBytes(r, path, content);
    try state.privateDir(r, target);
    std.Io.Dir.cwd().symLinkAtomic(r.io, asset, link, .{ .is_directory = true }) catch |err| return r.failPath("symlink", link, err);
}
pub fn run(r: *Runtime, command: []const u8, args: []const []const u8, home: ?[]const u8, out: *std.Io.Writer) !void {
    const is_skill = std.mem.eql(u8, command, "skill");
    if (is_skill and args.len == 2 and std.mem.eql(u8, args[0], "show") and std.mem.eql(u8, args[1], "instance-guide")) return out.writeAll(@embedFile("assets/instance.md"));
    if (is_skill and args.len > 0 and std.mem.eql(u8, args[0], "setup")) {
        var target: []const u8 = "";
        var n: usize = 1;
        while (n < args.len) : (n += 1) {
            const raw = args[n];
            if (std.mem.eql(u8, raw, "--") and n + 1 == args.len) break;
            if (!std.mem.startsWith(u8, raw, "-")) return r.fail("unexpected arguments", .{});
            const flag = std.mem.trimStart(u8, raw, "-");
            const eq = std.mem.indexOfScalar(u8, flag, '=');
            const key = if (eq) |at| flag[0..at] else flag;
            if (std.mem.eql(u8, key, "help") or std.mem.eql(u8, key, "h")) {
                r.prelude = @import("usage.zig").forCommand(.skill);
                return r.fail("flag: help requested", .{});
            }
            if (!std.mem.eql(u8, key, "target")) return @import("cli.zig").flagError(r, .skill, "flag provided but not defined: -{s}", .{key});
            target = if (eq) |at| flag[at + 1 ..] else value: {
                n += 1;
                if (n == args.len) return @import("cli.zig").flagError(r, .skill, "flag needs an argument: -target", .{});
                break :value args[n];
            };
        }
        if (target.len == 0) return r.fail("--target PATH is required", .{});
        target = try @import("instance.zig").resolvePath(r, try std.process.currentPathAlloc(r.io, r.a), target);
        const owner = try std.mem.concat(r.a, u8, &.{ target, ".jeeves-assets" });
        const held = try state.lock(r, try r.path(&.{ owner, "setup.lock" }), true);
        defer held.close(r.io);
        var links: std.json.ObjectMap = .{};
        for (names) |name| {
            try setupOne(r, target, owner, name, try skill(r, name, null));
            try links.put(r.a, name, .{ .string = try r.path(&.{ target, name }) });
        }
        var sorted: std.json.Value = .{ .object = links };
        @import("json_order.zig").object(&sorted);
        try std.json.Stringify.value(.{ .skills = sorted, .target = target }, .{}, out);
        return out.writeByte('\n');
    }
    if (args.len != 2 or !std.mem.eql(u8, args[0], "show")) return r.fail("usage: {s} show NAME", .{command});
    const i: ?Instance = if (home != null or !is_skill) try @import("instance.zig").resolve(r, home) else null;
    if (is_skill) return out.writeAll(try skill(r, args[1], i));
    if (!std.mem.eql(u8, args[1], "worker-brief")) return r.fail("unknown prompt {s}", .{try std.json.Stringify.valueAlloc(r.a, args[1], .{})});
    try out.writeAll(try workerBrief(i.?));
}
