// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Runtime = @import("runtime.zig").Runtime;
const validSeconds = @import("instance.zig").validSeconds;
const reports = @import("reports.zig");
const workers = @import("workers.zig");

const eql = std.mem.eql;

pub const Command = enum {
    help,
    version,
    update,
    doctor,
    init,
    start,
    stop,
    restart,
    status,
    activity,
    tasks,
    watch,
    events,
    intercom,
    worker,
    deputy,
    release,
    watchdog,
    guard,
    brief,
    handoff,
    home,
    intake,
    new,
    note,
    read,
    projects,
    report,
    overview,
    artifacts,
    artifact,
    unread,
    housekeeping,
    @"local-changes",
    plugin,
    skill,
    prompt,
};

pub const WorkerAction = enum { launch, exec, attach, @"resume", park, list, stop };

pub const Options = struct {
    command: Command = .help,
    home: ?[]const u8 = null,
    rest: []const []const u8 = &.{},
    initialize: @import("initialize.zig").Options = .{},
    json: bool = false,
    plain: bool = false,

    dry_run: bool = false,
    report_action: enum { read, mark, reply, pending, ack } = .read,
    expected_status: []const u8 = "",
    kind: []const u8 = "",
    id: []const u8 = "",
    revision: []const u8 = "",
    task_close: bool = false,
    offset: usize = 0,
    width: usize = 0,
    follow: bool = false,
    wait: bool = false,
    include_projects: bool = true,
    poll: f64 = 1,
    interval: ?f64 = null,
    watchdog_interval: ?f64 = null,
    checks: usize = 0,
    open_app: bool = false,
    commits: bool = false,
    // Reports
    project: []const u8 = "",
    note: reports.NoteOptions = .{},
    decisions: bool = false,
    closed: bool = false,
    all: bool = false,
    needs_you: bool = false,
    // One decision: a Bead ID, a report entry ID, and how to open its board.
    task: []const u8 = "",
    entry: []const u8 = "",
    // progress or decisions, once the entry is found. It names the tab.
    entry_kind: []const u8 = "",
    open: bool = false,
    background: bool = false,
    // Deputies
    name: []const u8 = "",
    epics: []const []const u8 = &.{},
    projects: []const []const u8 = &.{},
    // Restart
    finish_pid: i32 = 0,
    finish_start: []const u8 = "",
    // Workers
    worker_action: WorkerAction = .list,
    claim: []const u8 = "",
    attach: workers.AttachOptions = .{},
    worker_launch: workers.LaunchOptions = .{},
    keep_tab: bool = false,
    expected: workers.Expected = .{},
    pub fn view(o: Options) ?[]const u8 {
        return switch (o.command) {
            .projects, .unread => "reports",
            .tasks, .status => "work",
            .housekeeping, .@"local-changes" => @tagName(o.command),
            else => null,
        };
    }
};

// A Bead ID or its short suffix. It travels to Rex as a filter and a tab title.
pub fn validTask(id: []const u8) bool {
    if (id.len == 0 or id.len > 96 or !std.ascii.isAlphanumeric(id[0]) or !std.ascii.isAlphanumeric(id[id.len - 1])) return false;
    for (id) |c| if (!std.ascii.isAlphanumeric(c) and std.mem.indexOfScalar(u8, "._-", c) == null) return false;
    return std.mem.indexOf(u8, id, "--") == null;
}

pub fn flagError(r: *Runtime, command: Command, comptime format: []const u8, args: anytype) error{ Usage, OutOfMemory } {
    const message = try std.fmt.allocPrint(r.a, format, args);
    r.prelude = @import("usage.zig").forCommand(command);
    return r.usage("{s}", .{message});
}

pub fn parseBool(r: *Runtime, command: Command, key: []const u8, value: ?[]const u8) !bool {
    const v = value orelse return true;
    if (eql(u8, v, "true") or eql(u8, v, "1")) return true;
    if (eql(u8, v, "false") or eql(u8, v, "0")) return false;
    return flagError(r, command, "invalid boolean value for --{s}: {s}", .{ key, v });
}

fn splitFlag(raw: []const u8) struct { key: []const u8, value: ?[]const u8 } {
    const body = if (std.mem.startsWith(u8, raw, "--")) raw[2..] else raw[1..];
    if (std.mem.indexOfScalar(u8, body, '=')) |eq| {
        return .{ .key = body[0..eq], .value = body[eq + 1 ..] };
    }
    return .{ .key = body, .value = null };
}

fn needValue(r: *Runtime, command: Command, args: []const []const u8, n: *usize, key: []const u8, value: ?[]const u8) ![]const u8 {
    if (value) |v| return v;
    n.* += 1;
    if (n.* >= args.len or flagShaped(args[n.*])) return flagError(r, command, "flag --{s} requires a value", .{key});
    return args[n.*];
}

// Only management flags belong to Jeeves. A run operation owns its entire tail.
pub fn pluginScope(r: *Runtime, args: []const []const u8) !struct { args: []const []const u8, scope: ?@import("plugin_scope.zig").Scope } {
    if (args.len >= 3 and eql(u8, args[args.len - 2], "--scope") and !eql(u8, args[0], "run")) {
        for ([_][]const u8{ "install", "upgrade", "update", "list", "status", "uninstall", "remove", "enable", "disable" }) |op| {
            if (eql(u8, args[0], op)) break;
        } else return r.usage("unsupported --scope", .{});
        const scope = std.meta.stringToEnum(@import("plugin_scope.zig").Scope, args[args.len - 1]) orelse return r.usage("expected scope user, project or local", .{});
        return .{ .scope = scope, .args = args[0 .. args.len - 2] };
    }
    return .{ .scope = null, .args = args };
}
fn pluginFlagEnd(args: []const []const u8) usize {
    var have_op = false;
    var skip_value = false;
    for (args, 0..) |arg, n| {
        if (skip_value) {
            skip_value = false;
            continue;
        }
        if (eql(u8, arg, "--home") or eql(u8, arg, "--color")) {
            skip_value = true;
            continue;
        }
        if (std.mem.startsWith(u8, arg, "--home=") or std.mem.startsWith(u8, arg, "--color=")) continue;
        if (eql(u8, arg, "--")) return n;
        if (eql(u8, arg, "--json") or std.mem.startsWith(u8, arg, "--json=")) continue;
        if (!have_op and eql(u8, arg, "run")) return n;
        have_op = true;
    }
    return args.len;
}

pub fn wantsJson(args: []const []const u8) bool {
    var rest = args;
    while (rest.len > 0) {
        if (rest.len > 2 and (eql(u8, rest[0], "--home") or eql(u8, rest[0], "--color"))) {
            rest = rest[2..];
        } else if (std.mem.startsWith(u8, rest[0], "--home=") or std.mem.startsWith(u8, rest[0], "--color=")) {
            rest = rest[1..];
        } else break;
    }
    if (rest.len != 0 and eql(u8, rest[0], "plugin")) rest = rest[1..][0..pluginFlagEnd(rest[1..])];
    var enabled = false;
    for (rest) |arg| {
        if (eql(u8, arg, "--")) break;
        if (eql(u8, arg, "--json") or eql(u8, arg, "--json=true") or eql(u8, arg, "--json=1")) enabled = true;
        if (eql(u8, arg, "--json=false") or eql(u8, arg, "--json=0")) enabled = false;
    }
    return enabled;
}

pub fn flagShaped(arg: []const u8) bool {
    return arg.len > 1 and arg[0] == '-';
}

fn isHelp(key: []const u8) bool {
    return eql(u8, key, "help") or eql(u8, key, "h");
}

fn parseInit(r: *Runtime, original: Options, args: []const []const u8) !Options {
    var o = original;
    var n: usize = 0;
    while (n < args.len) : (n += 1) {
        const raw = args[n];
        if (eql(u8, raw, "--")) {
            n += 1;
            break;
        }
        if (raw.len < 2 or raw[0] != '-') break;
        const f = splitFlag(raw);
        if (isHelp(f.key)) {
            r.prelude = @import("usage.zig").forCommand(.init);
            return r.usage("help requested", .{});
        }
        if (eql(u8, f.key, "source-root")) {
            o.initialize.source_root = try needValue(r, .init, args, &n, f.key, f.value);
        } else if (eql(u8, f.key, "yes")) {
            o.initialize.yes = try parseBool(r, .init, f.key, f.value);
        } else if (eql(u8, f.key, "dry-run")) {
            o.initialize.dry_run = try parseBool(r, .init, f.key, f.value);
        } else if (eql(u8, f.key, "json")) {
            o.initialize.json = try parseBool(r, .init, f.key, f.value);
        } else if (eql(u8, f.key, "start-at-login")) {
            o.initialize.login = try parseBool(r, .init, f.key, f.value);
        } else return flagError(r, .init, "unknown flag --{s}", .{f.key});
    }
    if (o.home) |home| if (std.mem.trim(u8, home, " \t\r\n").len == 0) return r.usage("Jeeves home selection is empty", .{});
    if (args.len - n > 1 or (o.home != null and n != args.len) or (o.initialize.yes and !o.initialize.login) or (o.initialize.json and o.initialize.login)) {
        return r.usage("usage: jeeves init [--dry-run] [--source-root PATH] [--json | --start-at-login [--yes]] [PATH]; use PATH or --home, not both", .{});
    }
    o.initialize.path = if (n < args.len) args[n] else o.home orelse "";
    return o;
}

fn parseDeputy(r: *Runtime, original: Options, args: []const []const u8) !Options {
    var o = original;
    if (args.len == 0) return r.usage("{s} requires a deputy name", .{@tagName(o.command)});
    o.name = args[0];
    var epics: std.array_list.Managed([]const u8) = .init(r.a);
    var projects_: std.array_list.Managed([]const u8) = .init(r.a);
    var n: usize = 1;
    while (n < args.len) : (n += 1) {
        if (eql(u8, args[n], "--projects")) {
            n += 1;
            if (n == args.len or flagShaped(args[n])) return r.usage("--projects requires a folder", .{});
            try projects_.append(args[n]);
        } else if (std.mem.startsWith(u8, args[n], "--projects=")) {
            try projects_.append(args[n][11..]);
        } else if (std.mem.startsWith(u8, args[n], "-")) {
            return r.usage("unexpected option {s}", .{args[n]});
        } else {
            try epics.append(args[n]);
        }
    }
    if (o.command == .release and (epics.items.len > 0 or projects_.items.len > 0)) {
        return r.usage("release requires only a name", .{});
    }
    o.epics = epics.items;
    o.projects = projects_.items;
    return o;
}

fn parseWorker(r: *Runtime, original: Options, args: []const []const u8) !Options {
    var o = original;
    if (args.len == 0) return flagError(r, .worker, "worker requires a subcommand: launch, exec, attach, resume, park, list, or stop", .{});
    if (eql(u8, args[0], "--help") or eql(u8, args[0], "-h")) {
        r.prelude = @import("usage.zig").forCommand(.worker);
        return r.usage("help requested", .{});
    }
    o.worker_action = std.meta.stringToEnum(WorkerAction, args[0]) orelse return flagError(r, .worker, "unknown worker subcommand: {s}", .{args[0]});
    const rest = args[1..];
    var n: usize = 0;
    if (o.worker_action == .@"resume" or o.worker_action == .park or o.worker_action == .stop or o.worker_action == .exec) {
        if (rest.len == 0 or std.mem.startsWith(u8, rest[0], "-")) return flagError(r, .worker, "worker {s} requires a worker name", .{@tagName(o.worker_action)});
        o.name = rest[0];
        n = 1;
    }
    while (n < rest.len) : (n += 1) {
        const raw = rest[n];
        if (eql(u8, raw, "--")) {
            if (n + 1 != rest.len) return flagError(r, .worker, "unexpected worker arguments", .{});
            break;
        }
        if (raw.len < 2 or raw[0] != '-') return flagError(r, .worker, "unexpected worker argument: {s}", .{raw});
        const f = splitFlag(raw);
        if (isHelp(f.key)) {
            r.prelude = @import("usage.zig").forCommand(.worker);
            return r.usage("help requested", .{});
        }
        switch (o.worker_action) {
            .@"resume", .park => return flagError(r, .worker, "unknown flag --{s}", .{f.key}),
            .attach => {
                const value = try needValue(r, .worker, rest, &n, f.key, f.value);
                if (eql(u8, f.key, "id")) {
                    o.attach.id = value;
                } else if (eql(u8, f.key, "path")) {
                    o.attach.path = value;
                } else if (eql(u8, f.key, "source")) {
                    o.attach.source = std.meta.stringToEnum(workers.Source, value) orelse return flagError(r, .worker, "invalid native source", .{});
                } else return flagError(r, .worker, "unknown flag --{s}", .{f.key});
            },
            .exec => {
                if (!eql(u8, f.key, "claim")) return flagError(r, .worker, "unknown flag --{s}", .{f.key});
                o.claim = try needValue(r, .worker, rest, &n, f.key, f.value);
            },
            .launch => {
                if (eql(u8, f.key, "read-only")) {
                    o.worker_launch.read_only = try parseBool(r, .worker, f.key, f.value);
                } else if (eql(u8, f.key, "role")) {
                    const value = try needValue(r, .worker, rest, &n, f.key, f.value);
                    o.worker_launch.role = std.meta.stringToEnum(workers.Role, value) orelse return flagError(r, .worker, "unsupported worker role {s}", .{value});
                } else if (eql(u8, f.key, "add-dir")) {
                    try o.worker_launch.extra_dirs.append(r.a, try needValue(r, .worker, rest, &n, f.key, f.value));
                } else if (eql(u8, f.key, "name")) {
                    o.worker_launch.name = try needValue(r, .worker, rest, &n, f.key, f.value);
                } else if (eql(u8, f.key, "title")) {
                    o.worker_launch.title = try needValue(r, .worker, rest, &n, f.key, f.value);
                } else if (eql(u8, f.key, "session")) {
                    o.worker_launch.session = try needValue(r, .worker, rest, &n, f.key, f.value);
                } else if (eql(u8, f.key, "task")) {
                    o.worker_launch.task = try needValue(r, .worker, rest, &n, f.key, f.value);
                } else if (eql(u8, f.key, "cwd")) {
                    o.worker_launch.cwd = try needValue(r, .worker, rest, &n, f.key, f.value);
                } else if (eql(u8, f.key, "brief")) {
                    o.worker_launch.brief = try needValue(r, .worker, rest, &n, f.key, f.value);
                } else if (eql(u8, f.key, "prompt")) {
                    o.worker_launch.prompt = try needValue(r, .worker, rest, &n, f.key, f.value);
                } else return flagError(r, .worker, "unknown flag --{s}", .{f.key});
            },
            .list => {
                if (eql(u8, f.key, "json")) {
                    o.json = try parseBool(r, .worker, f.key, f.value);
                } else if (eql(u8, f.key, "width")) {
                    const v = try needValue(r, .worker, rest, &n, f.key, f.value);
                    const parsed = std.fmt.parseInt(i64, v, 0) catch return flagError(r, .worker, "invalid integer for --width: {s}", .{v});
                    if (parsed < 0) return r.usage("width must not be negative", .{});
                    o.width = @intCast(parsed);
                } else return flagError(r, .worker, "unknown flag --{s}", .{f.key});
            },
            .stop => {
                if (eql(u8, f.key, "keep-tab")) {
                    o.keep_tab = try parseBool(r, .worker, f.key, f.value);
                } else if (eql(u8, f.key, "json")) {
                    o.json = try parseBool(r, .worker, f.key, f.value);
                } else if (eql(u8, f.key, "expect-task")) {
                    o.expected.task = try needValue(r, .worker, rest, &n, f.key, f.value);
                } else if (eql(u8, f.key, "expect-generation")) {
                    const v = try needValue(r, .worker, rest, &n, f.key, f.value);
                    o.expected.generation = std.fmt.parseInt(u64, v, 10) catch return flagError(r, .worker, "invalid integer for --expect-generation: {s}", .{v});
                } else if (eql(u8, f.key, "expect-agent-session")) {
                    o.expected.agent_session = try needValue(r, .worker, rest, &n, f.key, f.value);
                } else if (eql(u8, f.key, "expect-block")) {
                    o.expected.block = try needValue(r, .worker, rest, &n, f.key, f.value);
                } else return flagError(r, .worker, "unknown flag --{s}", .{f.key});
            },
        }
    }
    return o;
}

/// Recognize a local help request without interpreting arbitrary option values or text after --.
pub fn helpCommand(argv: []const []const u8) ?Command {
    var args = argv;
    if (args.len > 2 and eql(u8, args[0], "--home") and !flagShaped(args[1])) args = args[2..] else if (args.len > 0 and std.mem.startsWith(u8, args[0], "--home=")) args = args[1..];
    if (args.len == 2 and eql(u8, args[0], "plugin") and eql(u8, args[1], "help")) return .plugin;
    if (args.len < 2 or !(eql(u8, args[args.len - 1], "--help") or eql(u8, args[args.len - 1], "-h"))) return null;
    const cmd = std.meta.stringToEnum(Command, args[0]) orelse return null;
    if (args.len == 2) return cmd;
    if (args.len == 3 and !flagShaped(args[1])) switch (cmd) {
        .worker, .intercom, .skill, .prompt => return cmd,
        else => {},
    };
    return null;
}

const ColorArgs = struct { mode: @import("color.zig").Mode = .auto, args: []const []const u8 };

pub fn colorArgs(r: *Runtime, args: []const []const u8) !ColorArgs {
    var result: ColorArgs = .{ .args = args };
    var n: usize = 0;
    var command = false;
    var end_flags = args.len;
    while (n < end_flags) : (n += 1) {
        const arg = args[n];
        if (eql(u8, arg, "--")) break;
        if (eql(u8, arg, "--home")) {
            n += 1;
            continue;
        }
        if (std.mem.startsWith(u8, arg, "--home=")) continue;
        const separate = eql(u8, arg, "--color");
        if (separate or std.mem.startsWith(u8, arg, "--color=")) {
            if (result.args.len != args.len) return r.usage("duplicate --color", .{});
            const end = n + @as(usize, if (separate) 2 else 1);
            if (end > args.len) return r.usage("--color requires auto, always or never", .{});
            const value = if (separate) args[n + 1] else arg[8..];
            result.mode = std.meta.stringToEnum(@import("color.zig").Mode, value) orelse return r.usage("--color requires auto, always or never", .{});
            result.args = try std.mem.concat(r.a, []const u8, &.{ args[0..n], args[end..] });
            n = end - 1;
        } else if (!command) {
            command = true;
            if (eql(u8, arg, "plugin")) end_flags = n + 1 + pluginFlagEnd(args[n + 1 ..]);
        }
    }
    return result;
}

// Normalize the home selector before local help, remote routing and parsing.
// Stop at -- so literal operands are never consumed as selectors.
pub fn globalArgs(r: *Runtime, args: []const []const u8) ![]const []const u8 {
    if (args.len < 2 or flagShaped(args[0])) return args;
    for (args[1..], 1..) |arg, n| {
        if (eql(u8, arg, "--")) break;
        const separate = eql(u8, arg, "--home");
        if (!separate and !std.mem.startsWith(u8, arg, "--home=")) continue;
        if (separate and (n + 1 == args.len or flagShaped(args[n + 1]))) return r.usage("--home requires a path", .{});
        const end = n + @as(usize, if (separate) 2 else 1);
        return std.mem.concat(r.a, []const u8, &.{ args[n..end], args[0..n], args[end..] });
    }
    return args;
}

fn parseReader(r: *Runtime, initial: Options, args: []const []const u8) !Options {
    var o = initial;
    var seen = std.StringHashMap(void).init(r.a);
    var pos = std.array_list.Managed([]const u8).init(r.a);
    var n: usize = 0;
    while (n < args.len) : (n += 1) {
        const arg = args[n];
        if (!flagShaped(arg)) {
            try pos.append(arg);
            continue;
        }
        const f = splitFlag(arg);
        if ((try seen.getOrPut(f.key)).found_existing) return r.usage("invalid: duplicate flag", .{});
        if (eql(u8, arg, "--json")) {
            o.json = true;
            continue;
        }
        if (o.command == .report and eql(u8, arg, "--stdin")) continue;
        const value = try needValue(r, o.command, args, &n, f.key, f.value);
        if (value.len == 0) return r.usage("invalid: empty value", .{});
        if (o.command == .report and eql(u8, f.key, "entry")) o.id = value else if (o.command == .artifacts and eql(u8, f.key, "worker")) o.name = value else if ((o.command == .artifact or o.command == .report) and eql(u8, f.key, "if-revision")) o.revision = value else if (o.command == .artifact and eql(u8, f.key, "offset")) o.offset = std.fmt.parseInt(usize, value, 10) catch return r.usage("invalid: expected byte offset", .{}) else return r.usage("invalid: unexpected flag", .{});
    }
    const p = pos.items;
    if (!o.json) return r.usage("invalid: --json is required", .{});
    switch (o.command) {
        .overview => if (p.len == 0) return o,
        .report => {
            const stdin = seen.contains("stdin");
            if (p.len == 3 and o.id.len != 0 and o.revision.len != 0) {
                if (eql(u8, p[0], "mark-read") and !stdin) o.report_action = .mark else if (eql(u8, p[0], "reply") and stdin) o.report_action = .reply else return r.usage("invalid: reply requires --stdin; mark-read takes no input", .{});
                o.project = p[1];
                o.kind = p[2];
            } else if (!stdin and o.id.len == 0 and o.revision.len == 0) {
                if (p.len == 1 and eql(u8, p[0], "pending")) {
                    o.report_action = .pending;
                    return o;
                }
                if (p.len != 2) return r.usage("invalid: expected project and kind", .{});
                if (eql(u8, p[0], "ack") and !eql(u8, p[1], "progress") and !eql(u8, p[1], "decisions")) {
                    o.report_action = .ack;
                    o.id = p[1];
                    return o;
                }
                o.project = p[0];
                o.kind = p[1];
            } else return r.usage("invalid: expected --entry and --if-revision", .{});
            try reports.validFolder(r, o.project);
            if (!eql(u8, o.kind, "progress") and !eql(u8, o.kind, "decisions")) return r.usage("invalid: expected progress or decisions", .{});
            return o;
        },
        .artifacts => if (p.len == 1) {
            o.project = p[0];
            return o;
        },
        .artifact => if (p.len == 2 and o.revision.len != 0) {
            o.project = p[0];
            o.id = p[1];
            return o;
        },
        else => unreachable,
    }
    return r.usage("invalid: check arguments with --help", .{});
}
pub fn parse(r: *Runtime, args_: []const []const u8) !Options {
    var o: Options = .{};
    var args = args_;
    if (args.len == 0) return o;
    if (eql(u8, args[0], "--home")) {
        if (args.len < 3 or flagShaped(args[1])) return r.usage("--home requires a path and command", .{});
        o.home = args[1];
        args = args[2..];
    } else if (std.mem.startsWith(u8, args[0], "--home=")) {
        o.home = args[0][7..];
        args = args[1..];
    }
    if (o.home) |home| if (std.mem.trim(u8, home, " \t\n\r").len == 0) return r.usage("Jeeves home selection is empty", .{});
    if (args.len == 0) return r.usage("a command is required", .{});
    if (args.len == 1 and (eql(u8, args[0], "--help") or eql(u8, args[0], "-h"))) return o;
    if (args.len == 1 and (eql(u8, args[0], "--version") or eql(u8, args[0], "version"))) {
        o.command = .version;
        return o;
    }
    o.command = std.meta.stringToEnum(Command, args[0]) orelse return r.usage("unexpected arguments; use --help", .{});
    if (o.command == .help and (args.len == 1 or (args.len == 2 and (eql(u8, args[1], "agent") or eql(u8, args[1], "remote"))))) {
        o.rest = args[1..];
        return o;
    }
    if (o.command == .help or o.command == .version) return r.usage("unexpected arguments; use --help", .{});

    const cmd_args = args[1..];
    if (o.command == .tasks and cmd_args.len > 0 and (eql(u8, cmd_args[0], "detail") or eql(u8, cmd_args[0], "reply") or eql(u8, cmd_args[0], "close"))) {
        o.task_close = eql(u8, cmd_args[0], "close");
        const reply = eql(u8, cmd_args[0], "reply");
        if (cmd_args.len != @as(usize, if (reply) 6 else if (o.task_close) 5 else 3) or !eql(u8, cmd_args[cmd_args.len - 1], "--json"))
            return r.usage("expected tasks detail ID --json, tasks close ID --if-revision HASH --json or tasks reply ID --if-revision HASH --stdin --json", .{});
        o.id = cmd_args[1];
        if (o.id.len == 0 or !std.ascii.isAlphanumeric(o.id[0])) return r.usage("invalid task ID", .{});
        for (o.id) |c| if (!std.ascii.isAlphanumeric(c) and c != '.' and c != '-' and c != '_') return r.usage("invalid task ID", .{});
        if (reply or o.task_close) {
            if (!eql(u8, cmd_args[2], "--if-revision") or !@import("report_store.zig").hex(cmd_args[3]) or (reply and !eql(u8, cmd_args[4], "--stdin")))
                return r.usage("expected --if-revision HASH and --stdin only for replies", .{});
            o.revision = cmd_args[3];
        }
        o.json = true;
        return o;
    }
    switch (o.command) {
        .report, .overview, .artifacts, .artifact => return parseReader(r, o, cmd_args),
        .init => return parseInit(r, o, cmd_args),
        .deputy, .release => return parseDeputy(r, o, cmd_args),
        .guard, .brief, .handoff, .home => {
            o.rest = cmd_args;
            return o;
        },
        .worker => return parseWorker(r, o, cmd_args),
        .plugin => {
            const end = pluginFlagEnd(cmd_args);
            var operands: std.ArrayList([]const u8) = .empty;
            for (cmd_args[0..end]) |arg| {
                if (eql(u8, arg, "--json") or std.mem.startsWith(u8, arg, "--json=")) {
                    o.json = try parseBool(r, .plugin, "json", splitFlag(arg).value);
                } else try operands.append(r.a, arg);
            }
            try operands.appendSlice(r.a, cmd_args[end..]);
            o.rest = operands.items;
            return o;
        },
        .skill, .prompt, .intercom, .intake, .new, .update => {
            o.rest = cmd_args;
            return o;
        },
        else => {},
    }

    if (cmd_args.len > 0 and !flagShaped(cmd_args[0])) {
        const a = cmd_args;
        if (o.command == .watchdog) {
            if ((a.len == 1 and eql(u8, a[0], "stats")) or (a.len == 4 and eql(u8, a[0], "reviewed")) or (a.len == 5 and eql(u8, a[0], "ack") and (eql(u8, a[4], "--useful") or eql(u8, a[4], "--noise")))) {
                o.rest = a;
                return o;
            }
            return r.usage("expected stats or ack TASK REVISION CATEGORY --useful|--noise", .{});
        }
        if (o.command == .@"local-changes") {
            const diff = a.len == 3 and eql(u8, a[0], "diff") and eql(u8, a[2], "--json");
            if (!diff) return r.usage("use diff PATH --json", .{});
            o.json = true;
            o.id = a[1];
            if (o.id.len == 0) return r.usage("expected repository path", .{});
            return o;
        }
        if (o.command == .housekeeping) {
            o.json = eql(u8, a[a.len - 1], "--json");
            const action_args = a[0 .. a.len - @as(usize, @intFromBool(o.json))];
            if ((action_args.len != 6 and action_args.len != 8) or !eql(u8, a[0], "act") or !eql(u8, a[1], "--kind") or !eql(u8, a[3], "--target") or a[4].len == 0 or !eql(u8, a[5], "--yes")) return r.usage("use act --kind ACTION --target ID --yes [--json]", .{});
            o.kind = a[2];
            for ([_][]const u8{ "close-tab", "kill-session", "trash-workspace", "forget-workspace" }) |kind| {
                if (eql(u8, kind, o.kind)) break;
            } else return r.usage("unknown housekeeping action", .{});
            if (action_args.len == 8) {
                if (!eql(u8, o.kind, "trash-workspace") or !eql(u8, a[6], "--expect") or (!eql(u8, a[7], "landed") and !eql(u8, a[7], "forgotten"))) return r.usage("expected --expect landed|forgotten", .{});
                o.expected_status = a[7];
            }
            o.id = a[4];
            return o;
        }
    }
    if (o.command == .read) {
        var positional = false;
        var k: usize = 0;
        while (k < cmd_args.len) : (k += 1) {
            const raw = cmd_args[k];
            if (eql(u8, raw, "--")) {
                if (k + 1 == cmd_args.len) break;
                if (k + 2 != cmd_args.len or o.project.len != 0) return flagError(r, .read, "read expects one project", .{});
                positional = true;
                o.project = cmd_args[k + 1];
                try reports.validFolder(r, o.project);
                break;
            }
            if (!flagShaped(raw)) {
                if (o.project.len != 0) return flagError(r, .read, "read expects one project", .{});
                positional = true;
                o.project = raw;
                try reports.validFolder(r, o.project);
                continue;
            }
            const f = splitFlag(raw);
            if (isHelp(f.key)) {
                r.prelude = @import("usage.zig").forCommand(.read);
                return r.usage("help requested", .{});
            }
            if (eql(u8, f.key, "closed")) {
                o.closed = try parseBool(r, .read, f.key, f.value);
            } else if (eql(u8, f.key, "decisions")) {
                o.decisions = try parseBool(r, .read, f.key, f.value);
            } else if (eql(u8, f.key, "all")) {
                o.all = try parseBool(r, .read, f.key, f.value);
            } else if (eql(u8, f.key, "dry-run")) {
                o.dry_run = try parseBool(r, .read, f.key, f.value);
            } else if (eql(u8, f.key, "json")) {
                o.json = try parseBool(r, .read, f.key, f.value);
            } else if (eql(u8, f.key, "project")) {
                if (o.project.len != 0) return flagError(r, .read, "read expects one project", .{});
                o.project = try needValue(r, .read, cmd_args, &k, f.key, f.value);
                try reports.validFolder(r, o.project);
            } else return flagError(r, .read, "unknown flag --{s}", .{f.key});
        }
        if (positional == o.closed or (o.dry_run and !o.closed) or (o.decisions and o.all)) return flagError(r, .read, "use read PROJECT or read --closed [--project PROJECT] [--dry-run]; choose --all or --decisions", .{});
        return o;
    }
    var rest = cmd_args;
    if ((o.command == .note or o.command == .unread or o.command == .projects) and rest.len > 0 and rest[0].len > 0 and rest[0][0] != '-') {
        o.project = rest[0];
        rest = rest[1..];
    }
    var n: usize = 0;
    while (n < rest.len) : (n += 1) {
        const raw = rest[n];
        if (raw.len < 2 or raw[0] != '-' or eql(u8, raw, "--")) {
            const tail = if (eql(u8, raw, "--")) rest[n + 1 ..] else rest[n..];
            if (o.command == .unread and o.project.len == 0 and tail.len == 1) {
                o.project = tail[0];
            } else if (tail.len > 0) {
                return r.usage("unexpected arguments; use --help", .{});
            }
            break;
        }
        const f = splitFlag(raw);
        if (isHelp(f.key)) {
            r.prelude = @import("usage.zig").forCommand(o.command);
            return r.usage("help requested", .{});
        }
        if (o.view() != null and eql(u8, raw, "--plain")) {
            o.plain = true;
            continue;
        }
        if (o.view() != null and (eql(u8, f.key, "open") or eql(u8, f.key, "background"))) {
            if (eql(u8, f.key, "open")) o.open = try parseBool(r, o.command, f.key, f.value) else o.background = try parseBool(r, o.command, f.key, f.value);
            continue;
        }
        if ((o.command == .tasks or o.command == .unread or o.command == .projects) and (eql(u8, f.key, "task") or eql(u8, f.key, "needs-you"))) {
            if (eql(u8, f.key, "task")) {
                o.task = try needValue(r, o.command, rest, &n, f.key, f.value);
                if (!validTask(o.task)) return flagError(r, o.command, "invalid task ID for --task: {s}", .{try std.json.Stringify.valueAlloc(r.a, o.task, .{})});
            } else o.needs_you = try parseBool(r, o.command, f.key, f.value);
            continue;
        }
        switch (o.command) {
            .doctor, .activity, .projects, .housekeeping => {
                if (!eql(u8, f.key, "json")) return flagError(r, o.command, "unknown flag --{s}", .{f.key});
                o.json = try parseBool(r, o.command, f.key, f.value);
            },
            .tasks, .status => {
                if (eql(u8, f.key, "json")) {
                    o.json = try parseBool(r, o.command, f.key, f.value);
                } else if (eql(u8, f.key, "width")) {
                    const v = try needValue(r, o.command, rest, &n, f.key, f.value);
                    const parsed = std.fmt.parseInt(i64, v, 0) catch return flagError(r, o.command, "invalid integer for --width: {s}", .{v});
                    if (parsed < 0) return r.usage("width must not be negative", .{});
                    o.width = @intCast(parsed);
                } else if (o.command == .tasks and eql(u8, f.key, "project")) {
                    o.project = try needValue(r, o.command, rest, &n, f.key, f.value);
                    try reports.validFolder(r, o.project);
                } else return flagError(r, o.command, "unknown flag --{s}", .{f.key});
            },
            .@"local-changes" => {
                if (eql(u8, f.key, "json")) {
                    o.json = try parseBool(r, o.command, f.key, f.value);
                } else if (eql(u8, f.key, "commits")) {
                    o.commits = try parseBool(r, o.command, f.key, f.value);
                } else return flagError(r, o.command, "unknown flag --{s}", .{f.key});
            },
            .start => {
                if (eql(u8, f.key, "open-app")) {
                    o.open_app = try parseBool(r, o.command, f.key, f.value);
                } else return flagError(r, o.command, "unknown flag --{s}", .{f.key});
            },
            .events => {
                if (eql(u8, f.key, "follow")) {
                    o.follow = try parseBool(r, o.command, f.key, f.value);
                } else if (eql(u8, f.key, "wait")) {
                    o.wait = try parseBool(r, o.command, f.key, f.value);
                } else if (eql(u8, f.key, "no-projects")) {
                    o.include_projects = !(try parseBool(r, o.command, f.key, f.value));
                } else if (eql(u8, f.key, "poll")) {
                    const v = try needValue(r, o.command, rest, &n, f.key, f.value);
                    o.poll = std.fmt.parseFloat(f64, v) catch return flagError(r, o.command, "invalid number for --poll: {s}", .{v});
                    if (!validSeconds(o.poll)) return r.usage("interval and poll must be finite non-negative seconds; checks must not be negative", .{});
                } else return flagError(r, o.command, "unknown flag --{s}", .{f.key});
            },
            .watch => {
                if (eql(u8, f.key, "checks")) {
                    const v = try needValue(r, o.command, rest, &n, f.key, f.value);
                    const parsed = std.fmt.parseInt(i64, v, 0) catch return flagError(r, o.command, "invalid integer for --checks: {s}", .{v});
                    if (parsed < 0) return r.usage("interval and poll must be finite non-negative seconds; checks must not be negative", .{});
                    o.checks = @intCast(parsed);
                } else if (eql(u8, f.key, "interval") or eql(u8, f.key, "watchdog-interval")) {
                    const v = try needValue(r, o.command, rest, &n, f.key, f.value);
                    const parsed = std.fmt.parseFloat(f64, v) catch return flagError(r, o.command, "invalid number for --{s}: {s}", .{ f.key, v });
                    if (!validSeconds(parsed)) return r.usage("interval and poll must be finite non-negative seconds; checks must not be negative", .{});
                    if (eql(u8, f.key, "interval")) o.interval = parsed else o.watchdog_interval = parsed;
                } else return flagError(r, o.command, "unknown flag --{s}", .{f.key});
            },
            .note => {
                if (eql(u8, f.key, "json")) {
                    o.json = try parseBool(r, o.command, f.key, f.value);
                } else if (eql(u8, f.key, "open")) {
                    o.open = try parseBool(r, o.command, f.key, f.value);
                } else if (eql(u8, f.key, "background")) {
                    o.background = try parseBool(r, o.command, f.key, f.value);
                } else if (eql(u8, f.key, "decision")) {
                    o.note.decision = try parseBool(r, o.command, f.key, f.value);
                } else if (eql(u8, f.key, "title")) {
                    o.note.title = try needValue(r, o.command, rest, &n, f.key, f.value);
                } else if (eql(u8, f.key, "whats-new")) {
                    o.note.whats_new = try needValue(r, o.command, rest, &n, f.key, f.value);
                } else return flagError(r, o.command, "unknown flag --{s}", .{f.key});
            },
            .unread => {
                if (eql(u8, f.key, "json")) {
                    o.json = try parseBool(r, o.command, f.key, f.value);
                } else if (eql(u8, f.key, "decisions")) {
                    o.decisions = try parseBool(r, o.command, f.key, f.value);
                } else if (eql(u8, f.key, "entry")) {
                    o.entry = try needValue(r, o.command, rest, &n, f.key, f.value);
                    if (o.entry.len != 64) return flagError(r, o.command, "invalid entry ID for --entry; copy the id from unread --json", .{});
                    for (o.entry) |c| if (!std.ascii.isDigit(c) and (c < 'a' or c > 'f')) return flagError(r, o.command, "invalid entry ID for --entry; copy the id from unread --json", .{});
                } else return flagError(r, o.command, "unknown flag --{s}", .{f.key});
            },
            .restart => {
                if (eql(u8, f.key, "finish-pid")) {
                    const v = try needValue(r, o.command, rest, &n, f.key, f.value);
                    const parsed = std.fmt.parseInt(i64, v, 0) catch return flagError(r, o.command, "invalid integer for --finish-pid: {s}", .{v});
                    o.finish_pid = std.math.cast(i32, parsed) orelse return r.usage("finish-pid out of range", .{});
                    if (o.finish_pid < 0) return r.usage("finish-pid must not be negative", .{});
                } else if (eql(u8, f.key, "finish-start")) {
                    o.finish_start = try needValue(r, o.command, rest, &n, f.key, f.value);
                } else return flagError(r, o.command, "unknown flag --{s}", .{f.key});
            },
            .stop, .watchdog => {
                return flagError(r, o.command, "unknown flag --{s}", .{f.key});
            },
            else => unreachable,
        }
    }
    if (o.json and o.plain) return r.usage("choose --json or --plain", .{});
    if (o.background) o.open = true;
    if (o.open and (o.json or o.plain)) return r.usage("--open and --background open a Rex board; drop --json or --plain", .{});
    if (o.command == .events and o.follow and o.wait) return r.usage("--follow and --wait are mutually exclusive", .{});
    if (o.command == .note and o.project.len == 0) return r.usage("note requires a project folder", .{});
    return o;
}
