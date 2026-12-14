// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Runtime = @import("runtime.zig").Runtime;
const Instance = @import("instance.zig").Instance;
const template = @import("template.zig");
pub const names = [_][]const u8{ "tell-jeeves", "housekeeping", "local-changes" };

const vcs = @import("vcs.zig");
pub fn toolCommand(i: Instance) ![]const u8 {
    return template.shellQuote(i.r, try std.process.executablePathAlloc(i.r.io, i.r.a));
}
pub fn skill(r: *Runtime, name: []const u8, instance: ?Instance) ![]const u8 {
    var source: ?[]const u8 = null;
    inline for (names) |n| if (std.mem.eql(u8, name, n)) {
        source = @embedFile("assets/" ++ n ++ ".md");
    };
    if (source == null) return r.usage("unknown skill {s}", .{try std.json.Stringify.valueAlloc(r.a, name, .{})});
    var data: std.StringHashMap([]const u8) = .init(r.a);
    const keys = [_][]const u8{ "Operator", "Context", "Command", "Repositories", "SessionLabel", "ManagerTab" };
    const vals = [_][]const u8{ "the operator", "Select a Jeeves home explicitly with --home PATH, or JEEVES_HOME, or a cwd marker. Never infer it from this skill's installation directory.", "jeeves", "the configured repositories.root tree", "the coordination group label", "the manager tab label" };
    for (keys, vals) |k, v| try data.put(k, v);
    try data.put("Home", "HOME");
    try data.put("Terminal", "the selected terminal host");
    try data.put("TerminalGuide", "Select a home first. Run `jeeves skill show housekeeping --home HOME` for its terminal guide before inspecting a pane.");
    const v = try vcs.preferred(r, if (instance) |i| i.config.tools.jj else "jj");
    try data.put("VCS", v);
    try data.put("HistoryRules", vcs.history(v));
    if (instance) |i| {
        if (i.config.operator.name.len == 0) return r.fail("operator.name is required", .{});
        try data.put("Terminal", @import("terminal_host.zig").name(i));
        try data.put("TerminalGuide", @import("terminal_host.zig").guide(i));
        try data.put("Operator", i.config.operator.name);
        try data.put("Context", try std.fmt.allocPrint(r.a, "Selected Jeeves home: {s}. Coordinator: {s}.", .{ i.root, i.config.identity.name }));
        try data.put("Home", try template.shellQuote(r, i.root));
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
    try data.put("CoordinatorID", i.config.identity.session_id);
    try data.put("Terminal", @import("terminal_host.zig").name(i));
    try data.put("TerminalGuide", @import("terminal_host.zig").guide(i));
    try data.put("Home", try template.shellQuote(r, i.root));
    try data.put("Peer", try template.shellQuote(r, i.config.identity.name));
    const command = try toolCommand(i);
    const bridge_worker = std.mem.eql(u8, i.config.agents.worker.program, "claude") or std.mem.eql(u8, i.config.agents.worker.program, "agy");
    try data.put("Command", if (bridge_worker) try std.mem.concat(r.a, u8, &.{ "/usr/bin/env -u JEEVES_HOST ", command }) else command);
    try data.put("WorkerProgram", i.config.agents.worker.program);
    return template.render(r, @embedFile("assets/worker-brief.md"), data);
}
fn reviewerBrief(i: Instance) ![]const u8 {
    var data: std.StringHashMap([]const u8) = .init(i.r.a);
    try data.put("Name", i.config.identity.name);
    try data.put("Home", try template.shellQuote(i.r, i.root));
    try data.put("Peer", try template.shellQuote(i.r, i.config.identity.name));
    try data.put("Program", i.config.agents.reviewer.program);
    try data.put("Command", try std.mem.concat(i.r.a, u8, &.{ "/usr/bin/env -u JEEVES_HOST ", try toolCommand(i) }));
    return template.render(i.r, @embedFile("assets/reviewer-brief.md"), data);
}
pub fn hash(bytes: []const u8) [64]u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    return std.fmt.bytesToHex(digest, .lower);
}
pub fn run(r: *Runtime, command: []const u8, args: []const []const u8, home: ?[]const u8, out: *std.Io.Writer) !void {
    const is_skill = std.mem.eql(u8, command, "skill");
    if (args.len == 2 and std.mem.indexOfScalar(u8, args[1], '/') != null and !@import("cli.zig").flagShaped(args[1])) return @import("plugins.zig").asset(r, command, args[0], args[1], home, out);
    if (is_skill and args.len == 2 and std.mem.eql(u8, args[0], "show") and std.mem.eql(u8, args[1], "jeeves-pi")) return out.writeAll(@import("skill_install.zig").extension);
    if (is_skill and args.len == 2 and std.mem.eql(u8, args[0], "show") and std.mem.eql(u8, args[1], "instance-guide")) return out.writeAll(@embedFile("assets/instance.md"));
    if (is_skill and args.len == 1 and (std.mem.eql(u8, args[0], "--help") or std.mem.eql(u8, args[0], "-h"))) return out.writeAll(@import("usage.zig").forCommand(.skill));
    if (is_skill and args.len > 0) {
        if (std.meta.stringToEnum(@import("skill_install.zig").Action, args[0])) |action|
            return @import("skill_install.zig").run(r, action, args[1..], out);
    }
    if (args.len != 2 or !std.mem.eql(u8, args[0], "show")) return r.usage("usage: {s} show NAME", .{command});
    const i: ?Instance = if (home != null or !is_skill) try @import("instance.zig").resolve(r, home) else null;
    if (is_skill) return out.writeAll(try skill(r, args[1], i));
    if (std.mem.eql(u8, args[1], "reviewer-brief")) return out.writeAll(try reviewerBrief(i.?));
    if (!std.mem.eql(u8, args[1], "worker-brief")) return r.usage("unknown prompt {s}", .{try std.json.Stringify.valueAlloc(r.a, args[1], .{})});
    try out.writeAll(try workerBrief(i.?));
}
