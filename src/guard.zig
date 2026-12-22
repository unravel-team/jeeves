// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const agents = @import("agents.zig");
const Str = []const u8;
const Value = std.json.Value;
const eql = std.mem.eql;
const Program = enum { claude, agy, pi };
const Tool = enum { write, edit, multiedit, notebookedit, write_file, edit_file, write_to_file, replace_file_content, multi_replace_file_content, apply_patch, bash, run_command, shell, interactive_shell, agent, task, invoke_subagent, run_workflow, swarm, read, read_file, grep, glob, find, ls, other };
const Rule = enum { A, B, none, invalid };
const Event = struct { role: agents.Role, tool: Tool, rule: Rule };
const Options = struct { role: agents.Role, program: Program, read_only: bool = false, enforce: bool = false };

fn parse(args: []const Str) !Options {
    var role: ?agents.Role = null;
    var program: ?Program = null;
    var inspect = false;
    var enforce = false;
    var n: usize = 0;
    while (n < args.len) : (n += 1) {
        const flag = args[n];
        if (eql(u8, flag, "--enforce")) enforce = true else if (eql(u8, flag, "--read-only")) inspect = true else {
            n += 1;
            if (n == args.len) return error.Usage;
            if (role == null and eql(u8, flag, "--role")) role = std.meta.stringToEnum(agents.Role, args[n]) orelse return error.Usage else if (program == null and eql(u8, flag, "--program")) program = std.meta.stringToEnum(Program, args[n]) orelse return error.Usage else return error.Usage;
        }
    }
    return .{ .role = role orelse return error.Usage, .program = program orelse return error.Usage, .read_only = inspect, .enforce = enforce };
}

fn field(v: Value, key: Str) Value {
    return if (v == .object) v.object.get(key) orelse .null else .null;
}
fn string(v: Value, key: Str) Str {
    const item = field(v, key);
    return if (item == .string) item.string else "";
}
fn toolName(name: Str) Tool {
    inline for (@typeInfo(Tool).@"enum".field_names) |key| if (std.ascii.eqlIgnoreCase(name, key)) return @field(Tool, key);
    return .other;
}

// Resolve the longest existing prefix. Never treat a dangling symlink as a new file.
fn inside(i: Instance, cwd: Str, path: Str) !bool {
    const r = i.r;
    if (path.len == 0 or std.mem.indexOfScalar(u8, path, 0) != null or path[0] == '~') return false;
    const absolute = if (std.fs.path.isAbsolute(path)) path else if (std.fs.path.isAbsolute(cwd)) try std.fs.path.join(r.a, &.{ cwd, path }) else return false;
    var parts = std.mem.tokenizeScalar(u8, absolute, '/');
    while (parts.next()) |part| if (eql(u8, part, "..")) return false;
    var parent = absolute;
    while (true) {
        const stat = std.Io.Dir.cwd().statFile(r.io, parent, .{ .follow_symlinks = false }) catch |err| switch (err) {
            error.FileNotFound => {
                parent = std.fs.path.dirname(parent) orelse return false;
                continue;
            },
            else => return false,
        };
        if (stat.kind == .file and stat.nlink != 1) return false;
        const real = try std.Io.Dir.cwd().realPathFileAlloc(r.io, parent, r.a);
        const target = try std.fs.path.resolve(r.a, &.{ real, std.mem.trimStart(u8, absolute[parent.len..], "/") });
        for ([_]Str{ i.root, i.base_state, i.config.log_dir }) |root| {
            if (root.len > 1 and @import("vcs.zig").contained(root, target)) return true;
        }
        return false;
    }
}

// Recognize direct launches and common command prefixes, not arbitrary shell programs.
fn launches(a: std.mem.Allocator, command: Str, depth: u8) bool {
    var segments = std.mem.tokenizeAny(u8, command, ";|&\n()`");
    while (segments.next()) |segment| {
        var words = std.process.Args.IteratorGeneral(.{ .single_quotes = true }).init(a, segment) catch return true;
        defer words.deinit();
        while (words.next()) |word| {
            if (eql(u8, word, "-u") or eql(u8, word, "--unset")) {
                _ = words.next();
                continue;
            }
            const base = std.fs.path.basename(word);
            if (eql(u8, word, "-i") or eql(u8, word, "-p") or std.mem.indexOfScalar(u8, word, '=') != null or eql(u8, base, "env") or eql(u8, base, "command") or eql(u8, base, "exec") or eql(u8, base, "sudo") or eql(u8, base, "nohup") or eql(u8, word, "--")) continue;
            for ([_]Str{ "sh", "bash", "zsh", "fish" }) |shell| if (eql(u8, shell, base)) {
                const flags = words.next() orelse break;
                if (std.mem.startsWith(u8, flags, "-") and std.mem.indexOfScalar(u8, flags, 'c') != null) {
                    const script = words.next() orelse break;
                    if (depth == 4 or launches(a, script, depth + 1)) return true;
                }
                break;
            };
            for ([_]Str{ "claude", "pi", "agy", "codex" }) |agent| if (eql(u8, agent, base)) {
                const arg = words.next() orelse return true;
                if (words.next() != null or (!eql(u8, arg, "--version") and !eql(u8, arg, "--help"))) return true;
            };
            break;
        }
    }
    return false;
}

test "agent command positions and exact informational arguments" {
    for ([_]Str{ "env -u HOME /opt/bin/claude", "exec 'agy' --help task", "true | command pi", "codex --version extra", "echo $(pi)" }) |cmd| try std.testing.expect(launches(std.testing.allocator, cmd, 0));
    for ([_]Str{ "git show pi", "command -p agy --help", "env X=1 /opt/bin/codex --version", "jeeves worker launch --name pi" }) |cmd| try std.testing.expect(!launches(std.testing.allocator, cmd, 0));
}

fn decide(a: std.mem.Allocator, profile: agents.Profile, tool: Tool, confined: bool, args: Value, command: Str) Rule {
    return switch (tool) {
        .agent, .task, .invoke_subagent, .run_workflow, .swarm => .B,
        .bash, .run_command, .shell => if (command.len == 0) .invalid else if (launches(a, command, 0)) .B else .none,
        .interactive_shell => if (field(args, "spawn") != .null or launches(a, command, 0)) .B else .none,
        .write, .edit, .multiedit, .notebookedit, .write_file, .edit_file, .write_to_file, .replace_file_content, .multi_replace_file_content, .apply_patch => switch (profile) {
            .inspect => .A,
            .coordinate => if (confined and tool != .apply_patch) .none else .A,
            .edit => .none,
        },
        else => .none,
    };
}

fn evaluate(i: Instance, o: Options) !Event {
    const r = i.r;
    var buf: [4096]u8 = undefined;
    var input = std.Io.File.Reader.init(.stdin(), r.io, &buf);
    const bytes = try input.interface.allocRemaining(r.a, .limited(16 * 1024 * 1024));
    const v = try std.json.parseFromSliceLeaky(Value, r.a, bytes, .{});
    const name = switch (o.program) {
        .claude => string(v, "tool_name"),
        .agy => string(field(v, "toolCall"), "name"),
        .pi => string(v, "toolName"),
    };
    const args = switch (o.program) {
        .claude => field(v, "tool_input"),
        .agy => field(field(v, "toolCall"), "args"),
        .pi => field(v, "input"),
    };
    if (name.len == 0) return error.BadEvent;
    const tool = toolName(name);
    const profile = o.role.profile(o.read_only);
    var confined = false;
    if (profile == .coordinate) for ([_]Str{ "file_path", "notebook_path", "path", "Path", "TargetFile", "AbsolutePath" }) |key| {
        if (field(args, key) == .null) continue;
        confined = inside(i, string(v, "cwd"), string(args, key)) catch false;
        if (!confined) break;
    };
    const command = string(args, if (o.program == .agy) "CommandLine" else "command");
    return .{ .role = o.role, .tool = tool, .rule = decide(r.a, profile, tool, confined, args, command) };
}

fn report(i: Instance, path: Str, out: *std.Io.Writer) !void {
    const r = i.r;
    var counts = std.AutoArrayHashMapUnmanaged(Event, usize).empty;
    var lines = std.mem.tokenizeScalar(u8, (try r.read(path)) orelse "", '\n');
    while (lines.next()) |line| {
        const event = try r.json(Event, line);
        const entry = try counts.getOrPut(r.a, event);
        if (!entry.found_existing) entry.value_ptr.* = 0;
        entry.value_ptr.* += 1;
    }
    try out.writeAll("ROLE TOOL RULE COUNT\n");
    for (counts.keys(), counts.values()) |event, count| try out.print("{s} {s} {s} {d}\n", .{ @tagName(event.role), @tagName(event.tool), @tagName(event.rule), count });
}

fn audit(i: Instance, path: Str, event: Event) !void {
    const r = i.r;
    if (std.Io.Dir.cwd().statFile(r.io, path, .{ .follow_symlinks = false })) |st| {
        if (st.kind != .file or st.nlink != 1 or st.permissions.toMode() & 0o077 != 0) return error.UnsafePath;
    } else |err| if (err != error.FileNotFound) return err;
    try @import("util").files.appendJSON(r, path, event);
}

pub fn run(i: Instance, args: []const Str, out: *std.Io.Writer) !void {
    const path = try i.r.path(&.{ i.base_state, "guard.jsonl" });
    if (args.len == 1 and eql(u8, args[0], "report")) return report(i, path, out);
    const o = parse(args) catch return i.r.usage("{s}", .{@import("usage.zig").forCommand(.guard)});
    const event = evaluate(i, o) catch Event{ .role = o.role, .tool = .other, .rule = .invalid };
    audit(i, path, event) catch std.debug.print("jeeves guard: cannot append audit event\n", .{});
    if (!(o.enforce or i.config.guard_enforce) or event.rule == .none) return out.writeAll("{}\n");
    const reason: Str = switch (event.rule) {
        .A => "This role cannot write here. Delegate project work with `jeeves worker launch`.",
        .B => "No hidden agents. Ask the coordinator to use `jeeves worker launch`.",
        else => "Invalid tool call. Check the Jeeves guard hook.",
    };
    switch (o.program) {
        .claude => try std.json.Stringify.value(.{ .hookSpecificOutput = .{ .hookEventName = "PreToolUse", .permissionDecision = "deny", .permissionDecisionReason = reason } }, .{}, out),
        .agy => try std.json.Stringify.value(.{ .decision = "deny", .reason = reason }, .{}, out),
        .pi => try std.json.Stringify.value(.{ .block = true, .reason = reason }, .{}, out),
    }
    try out.writeByte('\n');
}
