// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Runtime = @import("runtime.zig").Runtime;
const validSeconds = @import("instance.zig").validSeconds;

pub const Command = enum { help, version, doctor, init, tasks, events, watch, start, status, skill, prompt, intercom, intake, new, housekeeping, @"local-changes", @"session-learning", @"spring-clean" };
pub const Options = struct {
    command: Command = .help,
    initialize: @import("initialize.zig").Options = .{},
    home: ?[]const u8 = null,
    rest: []const []const u8 = &.{},
    json: bool = false,
    width: usize = 0,
    follow: bool = false,
    poll: f64 = 1,
    interval: ?f64 = null,
    watchdog_interval: ?f64 = null,
    checks: usize = 0,
    open_app: bool = false,
    commits: bool = false,
    learning_extract: bool = false,
    spring: @import("spring_clean.zig").Options = .{},
    extract: @import("session_extract.zig").Options = .{},
};
pub fn flagError(r: *Runtime, command: Command, comptime format: []const u8, args: anytype) error{ Reported, OutOfMemory } {
    const message = try std.fmt.allocPrint(r.a, format, args);
    r.prelude = try std.fmt.allocPrint(r.a, "{s}\n{s}", .{ message, @import("usage.zig").forCommand(command) });
    return r.fail("{s}", .{message});
}

fn parseInit(r: *Runtime, original: Options, args: []const []const u8) !Options {
    var o = original;
    var n: usize = 0;
    while (n < args.len) : (n += 1) {
        const raw = args[n];
        if (std.mem.eql(u8, raw, "--")) {
            n += 1;
            break;
        }
        if (raw.len < 2 or raw[0] != '-') break;
        const flag = if (std.mem.startsWith(u8, raw, "--")) raw[2..] else raw[1..];
        const eq = std.mem.indexOfScalar(u8, flag, '=');
        const key = if (eq) |at| flag[0..at] else flag;
        if (std.mem.eql(u8, key, "help") or std.mem.eql(u8, key, "h")) {
            r.prelude = @import("usage.zig").forCommand(.init);
            return r.fail("flag: help requested", .{});
        }
        if (std.mem.eql(u8, key, "source-root")) {
            o.initialize.source_root = if (eq) |at| flag[at + 1 ..] else value: {
                n += 1;
                if (n == args.len) return flagError(r, .init, "flag needs an argument: -source-root", .{});
                break :value args[n];
            };
        } else if (std.mem.eql(u8, key, "yes") or std.mem.eql(u8, key, "start-at-login")) {
            const b = if (eq) |at| value: {
                const text = flag[at + 1 ..];
                if (std.mem.eql(u8, text, "true") or std.mem.eql(u8, text, "1") or std.mem.eql(u8, text, "t") or std.mem.eql(u8, text, "T") or std.mem.eql(u8, text, "TRUE") or std.mem.eql(u8, text, "True")) break :value true;
                if (std.mem.eql(u8, text, "false") or std.mem.eql(u8, text, "0") or std.mem.eql(u8, text, "f") or std.mem.eql(u8, text, "F") or std.mem.eql(u8, text, "FALSE") or std.mem.eql(u8, text, "False")) break :value false;
                return flagError(r, .init, "invalid boolean value {s} for -{s}: parse error", .{ try std.json.Stringify.valueAlloc(r.a, text, .{}), key });
            } else true;
            if (std.mem.eql(u8, key, "yes")) o.initialize.yes = b else o.initialize.login = b;
        } else return flagError(r, .init, "flag provided but not defined: -{s}", .{key});
    }
    if (o.home) |home| if (std.mem.trim(u8, home, " \t\r\n").len == 0) return r.fail("Jeeves home selection is empty", .{});
    if (args.len - n > 1 or (o.home != null and n != args.len) or (o.initialize.yes and !o.initialize.login)) return r.fail("usage: jeeves init [--source-root PATH] [--start-at-login [--yes]] [PATH]; use PATH or --home, not both", .{});
    o.initialize.path = if (n < args.len) args[n] else o.home orelse "";
    return o;
}

pub fn parse(r: *Runtime, args_: []const []const u8) !Options {
    var o: Options = .{};
    var args = args_;
    if (args.len == 0) return o;
    if (std.mem.eql(u8, args[0], "--home")) {
        if (args.len < 3) return r.fail("--home requires a path and command", .{});
        o.home = args[1];
        args = args[2..];
    } else if (std.mem.startsWith(u8, args[0], "--home=")) {
        o.home = args[0][7..];
        args = args[1..];
    }
    if (args.len == 0) return r.fail("a command is required", .{});
    if (args.len == 1 and (std.mem.eql(u8, args[0], "--help") or std.mem.eql(u8, args[0], "-h"))) return o;
    if (args.len == 1 and std.mem.eql(u8, args[0], "--version")) {
        o.command = .version;
        return o;
    }
    o.command = std.meta.stringToEnum(Command, args[0]) orelse return r.fail("unexpected arguments; use --help", .{});
    if (o.command == .help or o.command == .version) return r.fail("unexpected arguments; use --help", .{});
    if (o.command == .init) return parseInit(r, o, args[1..]);
    if (o.command == .doctor or o.command == .skill or o.command == .prompt or o.command == .intercom or o.command == .intake or o.command == .new) {
        o.rest = args[1..];
        return o;
    }
    if (o.command == .@"session-learning") return parseLearning(r, o, args[1..]);
    var n: usize = 1;
    while (n < args.len) : (n += 1) {
        const raw = args[n];
        if (raw.len < 2 or raw[0] != '-') return r.fail("unexpected arguments; use --help", .{});
        if (std.mem.eql(u8, raw, "--")) {
            if (n + 1 != args.len) return r.fail("unexpected arguments; use --help", .{});
            break;
        }
        const flag = if (std.mem.startsWith(u8, raw, "--")) raw[2..] else raw[1..];
        const eq = std.mem.indexOfScalar(u8, flag, '=');
        const key = if (eq) |at| flag[0..at] else flag;
        var value: ?[]const u8 = if (eq) |at| flag[at + 1 ..] else null;
        if (std.mem.eql(u8, key, "h") or std.mem.eql(u8, key, "help")) {
            r.prelude = @import("usage.zig").forCommand(o.command);
            return r.fail("flag: help requested", .{});
        }
        const boolean = (std.mem.eql(u8, key, "json") and (o.command == .tasks or o.command == .status or o.command == .@"local-changes")) or (std.mem.eql(u8, key, "commits") and o.command == .@"local-changes") or (std.mem.eql(u8, key, "follow") and o.command == .events) or (std.mem.eql(u8, key, "open-app") and o.command == .start);
        if (boolean) {
            const b = if (value) |v| blk: {
                if (std.mem.eql(u8, v, "true") or std.mem.eql(u8, v, "1") or std.mem.eql(u8, v, "t") or std.mem.eql(u8, v, "T") or std.mem.eql(u8, v, "TRUE") or std.mem.eql(u8, v, "True")) break :blk true;
                if (std.mem.eql(u8, v, "false") or std.mem.eql(u8, v, "0") or std.mem.eql(u8, v, "f") or std.mem.eql(u8, v, "F") or std.mem.eql(u8, v, "FALSE") or std.mem.eql(u8, v, "False")) break :blk false;
                return flagError(r, o.command, "invalid boolean value {s} for -{s}: parse error", .{ try std.json.Stringify.valueAlloc(r.a, v, .{}), key });
            } else true;
            if (std.mem.eql(u8, key, "commits")) o.commits = b else if (std.mem.eql(u8, key, "json")) o.json = b else if (std.mem.eql(u8, key, "follow")) o.follow = b else o.open_app = b;
            continue;
        }
        if (o.command == .@"spring-clean" and (std.mem.eql(u8, key, "section") or std.mem.eql(u8, key, "since") or std.mem.eql(u8, key, "credential-budget"))) {
            if (value == null) {
                n += 1;
                if (n >= args.len) return flagError(r, o.command, "flag needs an argument: -{s}", .{key});
                value = args[n];
            }
            if (std.mem.eql(u8, key, "section")) o.spring.section = value.? else {
                const seconds = @import("spring_clean.zig").duration(value.?) catch return flagError(r, o.command, "invalid value {s} for flag -{s}: parse error", .{ try std.json.Stringify.valueAlloc(r.a, value.?, .{}), key });
                if (std.mem.eql(u8, key, "since")) o.spring.since = seconds else o.spring.credential_budget = seconds;
            }
            continue;
        }
        const width = std.mem.eql(u8, key, "width") and (o.command == .tasks or o.command == .status);
        const checks = std.mem.eql(u8, key, "checks") and o.command == .watch;
        const poll = std.mem.eql(u8, key, "poll") and o.command == .events;
        const interval = std.mem.eql(u8, key, "interval") and o.command == .watch;
        const watchdog = std.mem.eql(u8, key, "watchdog-interval") and o.command == .watch;
        if (!(width or checks or poll or interval or watchdog)) return flagError(r, o.command, "flag provided but not defined: -{s}", .{key});
        if (value == null) {
            n += 1;
            if (n >= args.len) return flagError(r, o.command, "flag needs an argument: -{s}", .{key});
            value = args[n];
        }
        if (width or checks) {
            const v = std.fmt.parseInt(i64, value.?, 0) catch |err| return flagError(r, o.command, "invalid value {s} for flag -{s}: {s}", .{ try std.json.Stringify.valueAlloc(r.a, value.?, .{}), key, if (err == error.Overflow) "value out of range" else "parse error" });
            if (v < 0) return r.fail("{s}", .{if (width) "width must not be negative" else "interval and poll must be finite non-negative seconds; checks must not be negative"});
            if (width) o.width = @intCast(v) else o.checks = @intCast(v);
        } else {
            const v = std.fmt.parseFloat(f64, value.?) catch return flagError(r, o.command, "invalid value {s} for flag -{s}: parse error", .{ try std.json.Stringify.valueAlloc(r.a, value.?, .{}), key });
            if (!validSeconds(v)) return r.fail("interval and poll must be finite non-negative seconds; checks must not be negative", .{});
            if (poll) o.poll = v else if (interval) o.interval = v else o.watchdog_interval = v;
        }
    }
    if ((o.command == .tasks or o.command == .status) and !o.json and o.width != 0 and o.width < 11) return r.fail("table needs at least 11 terminal columns; widen the terminal or use --json", .{});
    return o;
}

fn parseLearning(r: *Runtime, original: Options, args: []const []const u8) !Options {
    var o = original;
    if (args.len == 0) return r.fail("session-learning requires check or extract", .{});
    if (std.mem.eql(u8, args[0], "check")) {
        if (args.len != 1) return r.fail("session-learning check takes no arguments", .{});
        return o;
    }
    if (!std.mem.eql(u8, args[0], "extract")) return r.fail("session-learning requires check or extract", .{});
    o.learning_extract = true;
    var excluded: std.array_list.Managed([]const u8) = .init(r.a);
    var n: usize = 1;
    while (n < args.len) : (n += 1) {
        const raw = args[n];
        if (!std.mem.startsWith(u8, raw, "-") or raw.len == 1) return r.fail("unexpected extract arguments", .{});
        if (std.mem.eql(u8, raw, "--")) {
            if (n + 1 != args.len) return r.fail("unexpected extract arguments", .{});
            break;
        }
        const flag = std.mem.trimStart(u8, raw, "-");
        const at = std.mem.indexOfScalar(u8, flag, '=');
        const key = if (at) |p| flag[0..p] else flag;
        if (std.mem.eql(u8, key, "help") or std.mem.eql(u8, key, "h")) {
            r.prelude = @import("usage.zig").forCommand(o.command);
            return r.fail("flag: help requested", .{});
        }
        var known = false;
        inline for (.{ "since", "until", "out", "pi-root", "claude-root", "claude-live", "exclude-cwd", "max-message-chars" }) |name| if (std.mem.eql(u8, key, name)) {
            known = true;
        };
        if (!known) return flagError(r, o.command, "flag provided but not defined: -{s}", .{key});
        const value = if (at) |p| flag[p + 1 ..] else blk: {
            n += 1;
            if (n >= args.len) return flagError(r, o.command, "flag needs an argument: -{s}", .{key});
            break :blk args[n];
        };
        if (std.mem.eql(u8, key, "exclude-cwd")) {
            try excluded.append(value);
            continue;
        }
        if (std.mem.eql(u8, key, "max-message-chars")) {
            o.extract.max_message_chars = std.fmt.parseInt(i64, value, 0) catch |err| return flagError(r, o.command, "invalid value {s} for flag -{s}: {s}", .{ try std.json.Stringify.valueAlloc(r.a, value, .{}), key, if (err == error.Overflow) "value out of range" else "parse error" });
            continue;
        }
        var found = false;
        inline for (.{ "since", "until", "out", "pi_root", "claude_root", "claude_live" }, .{ "since", "until", "out", "pi-root", "claude-root", "claude-live" }) |field, name| if (std.mem.eql(u8, key, name)) {
            @field(o.extract, field) = value;
            found = true;
        };
        if (!found) return r.fail("flag provided but not defined: -{s}", .{key});
    }
    o.extract.exclude_cwd = excluded.items;
    return o;
}
