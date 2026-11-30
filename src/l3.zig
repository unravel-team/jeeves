// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Runtime = @import("runtime.zig").Runtime;
const Instance = @import("instance.zig").Instance;
const reports = @import("reports.zig");
pub const Command = enum { note, unread, projects, @"projects-watch", deputy, release, restart, stop, watchdog };
pub const Options = struct {
    command: Command,
    home: ?[]const u8 = null,
    project: []const u8 = "",
    name: []const u8 = "",
    epics: []const []const u8 = &.{},
    projects: []const []const u8 = &.{},
    note: reports.NoteOptions = .{},
    decisions: bool = false,
    needs_you: bool = false,
    poll: f64 = 3,
    checks: usize = 0,
    finish_pid: i32 = 0,
    finish_start: []const u8 = "",
};
fn usage(command: Command) []const u8 {
    return switch (command) {
        .note => "Usage of note:\n  -decision\n    \tWrite decisions.md\n  -title string\n    \tTitle for a new project folder\n  -whats-new string\n    \tSummary for the index row\n",
        .unread => "Usage of unread:\n  -decisions\n    \tInclude decisions\n  -needs-you\n    \tOnly entries containing needs you\n",
        .@"projects-watch" => "Usage of projects-watch:\n  -checks int\n    \tChecks (0 means unbounded)\n  -poll float\n    \tSave stabilization interval in seconds (default 3)\n",
        .restart => "Usage of restart:\n  -finish-pid int\n    \tInternal restart helper target\n  -finish-start string\n    \tInternal process birth evidence\n",
        .projects => "Usage of projects:\n",
        .watchdog => "Usage of watchdog:\n",
        .stop => "Usage of stop:\n",
        .deputy, .release => "",
    };
}
fn flagError(r: *Runtime, command: Command, comptime format: []const u8, args: anytype) error{ Reported, OutOfMemory } {
    const message = try std.fmt.allocPrint(r.a, format, args);
    r.prelude = try std.fmt.allocPrint(r.a, "{s}\n{s}", .{ message, usage(command) });
    return r.fail("{s}", .{message});
}
pub fn parse(r: *Runtime, argv: []const []const u8) !?Options {
    var args = argv;
    var home: ?[]const u8 = null;
    if (args.len > 0 and std.mem.eql(u8, args[0], "--home")) {
        if (args.len < 3) return null;
        home = args[1];
        args = args[2..];
    } else if (args.len > 0 and std.mem.startsWith(u8, args[0], "--home=")) {
        home = args[0][7..];
        args = args[1..];
    }
    if (args.len == 0) return null;
    const command = std.meta.stringToEnum(Command, args[0]) orelse return null;
    var o: Options = .{ .command = command, .home = home };
    args = args[1..];
    if (command == .deputy or command == .release) {
        if (args.len == 0) return r.fail("{s} requires a deputy name", .{@tagName(command)});
        o.name = args[0];
        var epics: std.array_list.Managed([]const u8) = .init(r.a);
        var projects_: std.array_list.Managed([]const u8) = .init(r.a);
        var n: usize = 1;
        while (n < args.len) : (n += 1) {
            if (std.mem.eql(u8, args[n], "--projects")) {
                n += 1;
                if (n == args.len) return r.fail("--projects requires a folder", .{});
                try projects_.append(args[n]);
            } else if (std.mem.startsWith(u8, args[n], "--projects=")) try projects_.append(args[n][11..]) else if (std.mem.startsWith(u8, args[n], "-")) return r.fail("unexpected option {s}", .{args[n]}) else try epics.append(args[n]);
        }
        if (command == .release and (epics.items.len > 0 or projects_.items.len > 0)) return r.fail("release requires only a name", .{});
        o.epics = epics.items;
        o.projects = projects_.items;
        return o;
    }
    if ((command == .note or command == .unread) and args.len > 0 and args[0].len > 0 and args[0][0] != '-') {
        o.project = args[0];
        args = args[1..];
    }
    var n: usize = 0;
    while (n < args.len) : (n += 1) {
        const raw = args[n];
        if (!std.mem.startsWith(u8, raw, "-") or std.mem.eql(u8, raw, "--")) {
            const rest = if (std.mem.eql(u8, raw, "--")) args[n + 1 ..] else args[n..];
            if (command == .unread and o.project.len == 0 and rest.len == 1) o.project = rest[0] else if (rest.len > 0) return r.fail("{s}", .{if (command == .restart or command == .stop or command == .watchdog) "unexpected arguments; use --help" else "unexpected report arguments"});
            break;
        }
        const flag = raw[if (std.mem.startsWith(u8, raw, "--")) @as(usize, 2) else 1..];
        const eq = std.mem.indexOfScalar(u8, flag, '=');
        const key = if (eq) |at| flag[0..at] else flag;
        var value: ?[]const u8 = if (eq) |at| flag[at + 1 ..] else null;
        if (std.mem.eql(u8, key, "h") or std.mem.eql(u8, key, "help")) {
            r.prelude = usage(command);
            return r.fail("flag: help requested", .{});
        }
        const decision = command == .note and std.mem.eql(u8, key, "decision");
        const decisions = command == .unread and std.mem.eql(u8, key, "decisions");
        const needs = command == .unread and std.mem.eql(u8, key, "needs-you");
        if (decision or decisions or needs) {
            var b = true;
            if (value) |v| {
                if (std.mem.eql(u8, v, "false") or std.mem.eql(u8, v, "0") or std.mem.eql(u8, v, "f") or std.mem.eql(u8, v, "F") or std.mem.eql(u8, v, "False") or std.mem.eql(u8, v, "FALSE")) b = false else if (!std.mem.eql(u8, v, "true") and !std.mem.eql(u8, v, "1") and !std.mem.eql(u8, v, "t") and !std.mem.eql(u8, v, "T") and !std.mem.eql(u8, v, "True") and !std.mem.eql(u8, v, "TRUE")) return flagError(r, command, "invalid boolean value {s} for -{s}: parse error", .{ try std.json.Stringify.valueAlloc(r.a, v, .{}), key });
            }
            if (decision) o.note.decision = b else if (decisions) o.decisions = b else o.needs_you = b;
            continue;
        }
        const title = command == .note and std.mem.eql(u8, key, "title");
        const news = command == .note and std.mem.eql(u8, key, "whats-new");
        const poll = command == .@"projects-watch" and std.mem.eql(u8, key, "poll");
        const checks = command == .@"projects-watch" and std.mem.eql(u8, key, "checks");
        const pid = command == .restart and std.mem.eql(u8, key, "finish-pid");
        const stamp = command == .restart and std.mem.eql(u8, key, "finish-start");
        if (!(title or news or poll or checks or pid or stamp)) return flagError(r, command, "flag provided but not defined: -{s}", .{key});
        if (value == null) {
            n += 1;
            if (n == args.len) return flagError(r, command, "flag needs an argument: -{s}", .{key});
            value = args[n];
        }
        const v = value.?;
        if (title) o.note.title = v else if (news) o.note.whats_new = v else if (stamp) o.finish_start = v else if (pid or checks) {
            const parsed = std.fmt.parseInt(i64, v, 0) catch |err| return flagError(r, command, "invalid value {s} for flag -{s}: {s}", .{ try std.json.Stringify.valueAlloc(r.a, v, .{}), key, if (err == error.Overflow) "value out of range" else "parse error" });
            if (pid) o.finish_pid = std.math.cast(i32, parsed) orelse return r.fail("finish-pid out of range", .{}) else {
                if (parsed < 0) return r.fail("poll must be finite non-negative seconds; checks must not be negative", .{});
                o.checks = @intCast(parsed);
            }
        } else o.poll = std.fmt.parseFloat(f64, v) catch return flagError(r, command, "invalid value {s} for flag -{s}: parse error", .{ try std.json.Stringify.valueAlloc(r.a, v, .{}), key });
    }
    if (o.finish_pid < 0) return r.fail("interval and poll must be finite non-negative seconds; checks must not be negative", .{});
    if (command == .note and o.project.len == 0) return r.fail("note requires a project folder", .{});
    if (!@import("instance.zig").validSeconds(o.poll)) return r.fail("poll must be finite non-negative seconds; checks must not be negative", .{});
    return o;
}
fn json(out: *std.Io.Writer, value: anytype) !void {
    try std.json.Stringify.value(value, .{}, out);
    try out.writeByte('\n');
}
pub fn run(i: Instance, o: Options, out: *std.Io.Writer) !void {
    switch (o.command) {
        .note => {
            var buffer: [4096]u8 = undefined;
            var input = std.Io.File.Reader.init(.stdin(), i.r.io, &buffer);
            const text = try input.interface.allocRemaining(i.r.a, .unlimited);
            try out.writeAll(try reports.note(i, o.project, text, o.note));
        },
        .unread => try out.writeAll(try reports.unread(i, o.project, o.decisions, o.needs_you)),
        .projects => try out.writeAll(try reports.projects(i)),
        .@"projects-watch" => try @import("projects_watch.zig").run(i, out, o.poll, o.checks),
        .deputy => try json(out, try @import("deputies.zig").appoint(i, o.name, o.epics, o.projects)),
        .release => try json(out, try @import("deputies.zig").release(i, o.name)),
        .watchdog => {
            try std.json.Stringify.value(try @import("watchdog.zig").dispatch(i), .{ .emit_null_optional_fields = false }, out);
            try out.writeByte('\n');
        },
        .stop => try json(out, try @import("stop.zig").run(i)),
        .restart => {
            if ((o.finish_pid == 0) != (o.finish_start.len == 0)) return i.r.fail("internal restart requires both PID and birth evidence", .{});
            try json(out, try @import("restart.zig").run(i, o.finish_pid, o.finish_start));
        },
    }
}
