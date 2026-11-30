// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const cli = @import("cli.zig");
const Runtime = @import("runtime.zig").Runtime;
const instance = @import("instance.zig");
const tasks = @import("tasks.zig");
const events = @import("events.zig");
const reports = @import("reports.zig");
const workers = @import("workers.zig");
test {
    _ = workers;
}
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
    \\  update       Check or install a release: [--check | vMAJOR.MINOR.PATCH] [--json].
    \\  doctor       Read-only prerequisite checks; works without a Jeeves home.
    \\  init         Create a new home: [--source-root PATH] [PATH].
    \\               --start-at-login offers a LaunchAgent; --yes confirms without prompting.
    \\  start        Create or reuse one interactive terminal-hosted manager.
    \\  status       Readable live terminal, manager and watcher evidence; --json for raw output.
    \\  tasks        Readable ready, active, inbox and due tracked work; --json for raw output.
    \\  watch        Check Beads and append durable wake-up events.
    \\               --interval SECONDS --checks N (0 means unbounded)
    \\  events       Print complete task, intercom, and (in --follow/--wait mode) report-edit events.
    \\               --follow | --wait --poll SECONDS --no-projects
    \\  intercom     listen | list | send | ask | reply (native control socket client; Node listener).
    \\  worker       launch | list | stop; manage visible workers with receipts and cwd locks.
    \\  housekeeping Inventory terminal tabs and configured jj workspaces or Git worktrees (no cleanup).
    \\  local-changes Report tracked local-only commits; --json or --commits.
    \\  skill        show NAME | setup | status | remove (local agent skills).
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
    \\Standalone maintenance binaries:
    \\  jeeves-spring-clean      Read-only system, MCP, skill, and credential audit JSON.
    \\  jeeves-session-learning  Inactivity-gated session learning check and private extractor.
    \\
    \\JEEVES_HOST declares remote operation for all commands except help/version/skill.
    \\Set JEEVES_REMOTE_BIN and JEEVES_HOME to absolute remote-host paths.
    \\JEEVES_REMOTE_SHELL selects sh (default) or fish quoting. JEEVES_SSH defaults to ssh.
    \\Bare intake edits locally before remote filing. Remote new uses the remote terminal backend.
    \\Runtime commands require config/jeeves.json in the selected Jeeves home.
    \\Only init --start-at-login can install a service, after confirmation.
    \\Interactive tab launches require operator approval.
    \\
;

fn writeJSON(out: *std.Io.Writer, value: anytype) !void {
    try std.json.Stringify.value(value, .{}, out);
    try out.writeByte('\n');
}

fn run(r: *Runtime, args: []const []const u8, out: *std.Io.Writer) !void {
    if (try @import("remote.zig").route(r, args)) return;
    var options = try cli.parse(r, args);
    switch (options.command) {
        .help => return out.writeAll(help),
        .version => return out.writeAll("jeeves " ++ version ++ "\n"),
        .update => {
            if (options.rest.len == 1 and std.mem.eql(u8, options.rest[0], "--help")) return out.writeAll(@import("usage.zig").forCommand(.update));
            return @import("update.zig").run(r, options.rest, out);
        },
        .init => return @import("initialize.zig").run(r, options.initialize, out),
        .doctor => return @import("doctor.zig").run(r, options.home, options.rest, out),
        .skill, .prompt => return @import("skills.zig").run(r, @tagName(options.command), options.rest, options.home, out),
        .intake, .new => return @import("intake.zig").run(r, @tagName(options.command), options.rest, options.home, out),
        else => {},
    }
    if (options.width == 0) options.width = @import("terminal.zig").stdoutWidth();
    if ((options.command == .tasks or options.command == .status or (options.command == .worker and options.worker_action == .list)) and !options.json and options.width < 11) {
        return r.fail("table needs at least 11 terminal columns; widen the terminal or use --json", .{});
    }
    const i = try instance.resolve(r, options.home);
    switch (options.command) {
        .housekeeping => try writeJSON(out, try @import("inventory.zig").run(i)),
        .@"local-changes" => {
            const rows = try @import("local_changes.zig").run(i);
            if (options.json) try writeJSON(out, rows) else try @import("local_changes.zig").table(i, rows, options.commits, out);
        },
        .tasks => {
            if (options.json) {
                const result = try tasks.query(i);
                try std.json.Stringify.value(result, .{ .emit_null_optional_fields = false }, out);
                try out.writeByte('\n');
            } else try out.writeAll(try @import("views.zig").tasksTable(i, options.width));
        },
        .events => {
            const mode: events.Mode = if (options.follow) .follow else if (options.wait) .wait else .once;
            try events.run(i, out, mode, options.poll, options.include_projects);
        },
        .watch => {
            const count = try @import("watch.zig").run(i, options.interval orelse i.config.watch.interval_seconds orelse 600, options.checks, options.watchdog_interval orelse i.config.watchdog.interval_seconds orelse 3600);
            try writeJSON(out, .{ .checks = count });
        },
        .start => try writeJSON(out, try @import("start.zig").start(i, options.open_app)),
        .status => {
            const result = try @import("start.zig").status(i);
            if (options.json) try writeJSON(out, result) else try out.writeAll(try @import("views.zig").statusTable(i, result, options.width));
        },
        .intercom => try @import("assets.zig").intercom(i, options.rest, out),
        .worker => switch (options.worker_action) {
            .launch => try writeJSON(out, try workers.launch(i, options.worker_launch)),
            .list => {
                const items = try workers.list(i);
                if (options.json) try writeJSON(out, items) else try out.writeAll(try workers.listTable(i, items, options.width));
            },
            .stop => try writeJSON(out, try workers.stop(i, options.name, options.keep_tab)),
        },
        .note => {
            var buffer: [4096]u8 = undefined;
            var input = std.Io.File.Reader.init(.stdin(), r.io, &buffer);
            const text = try input.interface.allocRemaining(r.a, .unlimited);
            try out.writeAll(try reports.note(i, options.project, text, options.note));
        },
        .unread => try out.writeAll(try reports.unread(i, options.project, options.decisions, options.needs_you)),
        .projects => try out.writeAll(try reports.projects(i)),
        .@"projects-watch" => try @import("projects_watch.zig").run(i, out, options.projects_poll, options.checks),
        .deputy => try writeJSON(out, try @import("deputies.zig").appoint(i, options.name, options.epics, options.projects)),
        .release => try writeJSON(out, try @import("deputies.zig").release(i, options.name)),
        .watchdog => {
            try std.json.Stringify.value(try @import("watchdog.zig").dispatch(i), .{ .emit_null_optional_fields = false }, out);
            try out.writeByte('\n');
        },
        .stop => try writeJSON(out, try @import("stop.zig").run(i)),
        .restart => {
            if ((options.finish_pid == 0) != (options.finish_start.len == 0)) return r.fail("internal restart requires both PID and birth evidence", .{});
            try writeJSON(out, try @import("restart.zig").run(i, options.finish_pid, options.finish_start));
        },
        .help, .version, .update, .doctor, .init, .skill, .prompt, .intake, .new => unreachable,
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
    const notice = @import("update_notice.zig");
    if (args.len == 2 and std.mem.eql(u8, args[1], notice.worker_arg)) return notice.worker(init, version);
    if (notice.eligible(args[1..])) notice.print(init, version);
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
