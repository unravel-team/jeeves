// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const cli = @import("cli.zig");
const Runtime = @import("runtime.zig").Runtime;
const instance = @import("instance.zig");
const tasks = @import("tasks.zig");
const events = @import("events.zig");
const version = @import("build_options").version;

const help =
    \\Usage: jeeves [--home PATH] <command> [options]
    \\
    \\Helpers for an interactive project coordinator.
    \\
    \\Options:
    \\  --help, -h   Show this help without loading a home.
    \\  --version    Print the local build version.
    \\  --home       Select the Jeeves home (then JEEVES_HOME, then local cwd marker).
    \\
    \\Commands:
    \\  doctor       Read-only prerequisite checks; works without a Jeeves home.
    \\  init         Create a new home: [--source-root PATH] [PATH].
    \\               --start-at-login offers a LaunchAgent; --yes confirms without prompting.
    \\  start        Create or reuse one interactive terminal-hosted manager.
    \\  status       Readable live terminal, manager and watcher evidence; --json for raw output.
    \\  tasks        Readable ready, active, inbox and due tracked work; --json for raw output.
    \\  watch        Check Beads and append durable wake-up events.
    \\               --interval SECONDS --checks N (0 means unbounded)
    \\  events       Print complete task and intercom lines with durable cursors.
    \\               --follow --poll SECONDS
    \\  intercom     listen | list | send | ask | reply (installed pi-intercom client).
    \\  housekeeping Inventory terminal tabs and configured jj workspaces or Git worktrees (no cleanup).
    \\  spring-clean Read-only cleanup review JSON; --section NAME --since 2160h.
    \\               --credential-budget 10m (shared transcript scan; discovery budgets are 30s).
    \\  local-changes Report tracked local-only commits; --json or --commits.
    \\  session-learning check | extract; configured visible review or private digests.
    \\  skill        show NAME | setup --target PATH (instance-neutral links).
    \\  prompt       show worker-brief (rendered for the selected instance).
    \\  intake       File an inbox request, never launch work.
    \\               --track | --drive | --drop --title TEXT --brief TEXT|- [--words TEXT]
    \\               [--project PATH | --no-project]
    \\  new          Open a separate background interview: [TOPIC] [project options].
    \\  note         PROJECT [--decision] [--title TEXT] [--whats-new TEXT]; text on stdin.
    \\  projects     List project unread, decision and needs-you counts.
    \\  unread       [PROJECT] [--decisions] [--needs-you]; print unread entries.
    \\  projects-watch  Watch stable uncommitted report edits (--poll SECONDS --checks N).
    \\  deputy       NAME EPIC... [--projects FOLDER]; transfer ownership to a new tab.
    \\  release      NAME; recover ownership after its deputy tab is closed.
    \\  restart      Replace the verified main manager after a committed handoff.
    \\  stop         Terminate the main manager, close its tab and clear its receipt.
    \\  watchdog     Open one read-only worker check for supervised active work.
    \\
    \\JEEVES_HOST declares remote operation for all commands except help/version/skill.
    \\Set JEEVES_REMOTE_BIN and JEEVES_HOME to absolute remote-host paths.
    \\JEEVES_REMOTE_SHELL selects fish (default) or sh quoting. JEEVES_SSH defaults to ssh.
    \\Bare intake edits locally before remote filing. Remote new uses the remote terminal backend.
    \\Runtime commands require config/jeeves.json in the selected Jeeves home.
    \\Only init --start-at-login can install a service, after confirmation.
    \\Interactive tab launches require operator approval.
    \\
;

fn run(r: *Runtime, args: []const []const u8, out: *std.Io.Writer) !void {
    if (try @import("remote.zig").route(r, args)) return;
    if (try @import("l3.zig").parse(r, args)) |l3_options| {
        return @import("l3.zig").run(try instance.resolve(r, l3_options.home), l3_options, out);
    }
    var options = try cli.parse(r, args);
    switch (options.command) {
        .help => return out.writeAll(help),
        .version => return out.writeAll("jeeves " ++ version ++ "\n"),
        .init => return @import("initialize.zig").run(r, options.initialize, out),
        .doctor => return @import("doctor.zig").run(r, options.home, options.rest, out),
        .skill, .prompt => return @import("skills.zig").run(r, @tagName(options.command), options.rest, options.home, out),
        .intake, .new => return @import("intake.zig").run(r, @tagName(options.command), options.rest, options.home, out),
        else => {},
    }
    if (options.command == .@"session-learning" and options.learning_extract) {
        try std.json.Stringify.value(try @import("session_extract.zig").run(r, options.extract), .{}, out);
        return out.writeByte('\n');
    }
    if (options.width == 0) options.width = @import("terminal.zig").stdoutWidth();
    if ((options.command == .tasks or options.command == .status) and !options.json and options.width < 11) return r.fail("table needs at least 11 terminal columns; widen the terminal or use --json", .{});
    const i = try instance.resolve(r, options.home);
    switch (options.command) {
        .@"spring-clean" => {
            try std.json.Stringify.value(try @import("spring_clean.zig").run(i, options.spring), .{}, out);
            try out.writeByte('\n');
        },
        .@"session-learning" => {
            try std.json.Stringify.value(try @import("session_learning.zig").run(i), .{}, out);
            try out.writeByte('\n');
        },
        .housekeeping => {
            try std.json.Stringify.value(try @import("inventory.zig").run(i), .{}, out);
            try out.writeByte('\n');
        },
        .@"local-changes" => {
            const rows = try @import("local_changes.zig").run(i);
            if (options.json) {
                try std.json.Stringify.value(rows, .{}, out);
                try out.writeByte('\n');
            } else try @import("local_changes.zig").table(i, rows, options.commits, out);
        },
        .tasks => {
            if (options.json) {
                const result = try tasks.query(i);
                try std.json.Stringify.value(result, .{ .emit_null_optional_fields = false }, out);
                try out.writeByte('\n');
            } else try out.writeAll(try @import("views.zig").tasksTable(i, options.width));
        },
        .events => try events.run(i, out, options.follow, options.poll),
        .watch => {
            const count = try @import("watch.zig").run(i, options.interval orelse i.config.watch.interval_seconds orelse 600, options.checks, options.watchdog_interval orelse i.config.watchdog.interval_seconds orelse 3600);
            try std.json.Stringify.value(.{ .checks = count }, .{}, out);
            try out.writeByte('\n');
        },
        .start => {
            const result = try @import("start.zig").start(i, options.open_app);
            try std.json.Stringify.value(result, .{}, out);
            try out.writeByte('\n');
        },
        .status => {
            const result = try @import("start.zig").status(i);
            if (options.json) {
                try std.json.Stringify.value(result, .{}, out);
                try out.writeByte('\n');
            } else try out.writeAll(try @import("views.zig").statusTable(i, result, options.width));
        },
        .help, .version, .doctor, .init, .skill, .prompt, .intake, .new => unreachable,
        .intercom => try @import("assets.zig").intercom(i, options.rest),
    }
}

fn runCancelable(r: *Runtime, args: []const []const u8, out: *std.Io.Writer) !void {
    const Race = union(enum) { work: anyerror!void, signal: anyerror!void };
    var buffer: [2]Race = undefined;
    var select = std.Io.Select(Race).init(r.io, &buffer);
    defer select.cancelDiscard();
    try select.concurrent(.signal, @import("signals.zig").wait, .{r.io});
    select.async(.work, run, .{ r, args, out });
    const first = try select.await();
    select.cancelDiscard();
    switch (first) {
        .work => |result| try result,
        .signal => return r.fail("context canceled", .{}),
    }
}

pub fn main(init: std.process.Init) void {
    @import("signals.zig").install();
    var r: Runtime = .{ .a = init.arena.allocator(), .io = init.io, .env = init.environ_map };
    const args = init.minimal.args.toSlice(r.a) catch std.process.exit(2);
    var buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.Writer.initStreaming(.stdout(), init.io, &buffer);
    runCancelable(&r, args[1..], &stdout.interface) catch |err| {
        var err_buffer: [1024]u8 = undefined;
        var stderr = std.Io.File.Writer.initStreaming(.stderr(), init.io, &err_buffer);
        if (r.prelude) |prelude| stderr.interface.writeAll(prelude) catch {};
        stderr.interface.print("jeeves: {s}\n", .{r.diagnostic orelse @import("errors.zig").reason(err)}) catch {};
        stderr.interface.flush() catch {};
        std.process.exit(if (err == error.ChildExited) r.child_exit_code else r.exit_code);
    };
    stdout.interface.flush() catch std.process.exit(2);
}
