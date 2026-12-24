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
    _ = @import("process.zig");
    _ = @import("table.zig");
    _ = @import("plugin_archive.zig");
    _ = reports;
    _ = @import("cockpit.zig");
    _ = @import("rex_assets.zig");
}
const version = @import("build_options").version;

const help =
    \\Usage: jeeves [options] <command> [command options]
    \\
    \\Daily commands:
    \\  projects, tasks, unread       Open reports or jump to workers and reply to tasks in Rex.
    \\  read                          Mark unread reports read by project or closed task.
    \\  intake, new, note             File a request, start an interview or write a note.
    \\  start, stop, restart, status  Control the manager and check its health.
    \\
    \\Setup commands:
    \\  init                          Create a home or refresh its Rex cockpit.
    \\  doctor                        Check tools and configuration.
    \\  update                        Check for or install a release.
    \\  skill                         Show, install, check or remove skills.
    \\
    \\Plugins:
    \\  housekeeping                  Inspect terminal tabs and workspaces.
    \\  local-changes                 Find commits not backed up on a remote.
    \\  plugin                        Manage plugins and run their commands.
    \\  spring-cleaning               Optional cleanup review (plugin ID: spring_cleaning).
    \\  session-learning              Optional session review (plugin ID: session_learning).
    \\
    \\Automation commands:
    \\  worker, deputy, release       Manage workers and delegate projects.
    \\  events, watch, intercom       Monitor work and exchange local messages.
    \\  guard                         Audit tool calls.
    \\  jeeves help agent             See all automation commands.
    \\  jeeves help remote            Learn how to run commands over SSH.
    \\
    \\Options:
    \\  --home PATH                   Select a Jeeves home.
    \\  --color WHEN                  Use auto, always or never (default: auto).
    \\  -h, --help                    Show help for Jeeves or a command.
    \\  --version                     Print the build version.
    \\
;
const agent_help =
    \\Agent and automation commands (use <command> --help for options):
    \\  report, overview           Read full reports and task groups as JSON.
    \\  artifacts, artifact        List and open project evidence as JSON.
    \\  worker, deputy, release    Launch workers or project reviewers; transfer or recover ownership.
    \\  brief, handoff, home       Write coordination files and commit owned paths.
    \\  guard                      Audit tool calls or report counts.
    \\  activity, watch, watchdog  Read activity, monitor tasks, and check workers.
    \\  events, intercom           Read events and exchange local messages.
    \\  plugin, skill, prompt      Manage packages and read worker-brief or reviewer-brief.
    \\
;
const remote_help =
    \\Remote commands:
    \\JEEVES_HOST declares remote operation for all commands except local commands. Plugin commands refuse remote operation.
    \\Set JEEVES_REMOTE_BIN and JEEVES_HOME to absolute remote-host paths.
    \\JEEVES_REMOTE_SHELL selects sh (default) or fish quoting. JEEVES_SSH defaults to ssh.
    \\Bare intake edits locally before remote filing. Remote new uses the remote Rex session.
    \\Runtime commands require config/jeeves.json in the selected Jeeves home.
    \\Only init --start-at-login can install a service, after confirmation.
    \\Interactive tab launches require operator approval.
    \\
;

fn writeJSON(out: *std.Io.Writer, value: anytype) !void {
    try std.json.Stringify.value(value, .{}, out);
    try out.writeByte('\n');
}

fn run(r: *Runtime, original: []const []const u8, out: *std.Io.Writer) !void {
    const colors = try cli.colorArgs(r, original);
    r.error_color = .forFile(colors.mode, r.io, r.env, .stderr());
    const args = try cli.globalArgs(r, colors.args);
    r.json_output = cli.wantsJson(args);
    if (r.json_output.?) r.error_color = .{} else r.color = .forFile(colors.mode, r.io, r.env, .stdout());
    const usage = @import("usage.zig");
    if (try @import("remote.zig").route(r, args, out)) return;
    if (cli.helpCommand(args)) |command| return usage.write(out, r.color, if (command == .help) help else usage.forCommand(command));
    var options = try cli.parse(r, args);
    switch (options.command) {
        .help => return usage.write(out, r.color, if (options.rest.len == 0) help else if (std.mem.eql(u8, options.rest[0], "agent")) agent_help else remote_help),
        .version => return out.writeAll("jeeves " ++ version ++ "\n"),
        .update => return @import("update.zig").run(r, options.home, options.rest, out),
        .init => return @import("initialize.zig").run(r, options.initialize, out),
        .doctor => return @import("doctor.zig").run(r, options.home, options.json, out),
        .plugin => return @import("plugins.zig").run(r, options.home, options.rest, options.json, out),
        .skill, .prompt => return @import("skills.zig").run(r, @tagName(options.command), options.rest, options.home, out),
        .intake, .new => return @import("intake.zig").run(r, @tagName(options.command), options.rest, options.home, out),
        else => {},
    }
    const i = try instance.resolve(r, options.home);
    // One entry gets a tab named after its project and kind. Find both before the board opens.
    if (options.command == .unread and options.entry.len != 0 and !options.json and !options.plain) {
        if (try reports.find(i, options.project, options.entry)) |entry| {
            options.project = entry.project;
            options.entry_kind = entry.kind;
        } else if (options.open) return r.fail("{s}", .{reports.no_entry}) else options.plain = true;
    }
    if (try @import("cockpit.zig").open(i, options, out)) return;
    const explicit_width = options.width != 0;
    if (!explicit_width) options.width = @import("terminal.zig").stdoutWidth();
    if ((options.command == .tasks or options.command == .status or (options.command == .worker and options.worker_action == .list)) and !options.json and options.width < 11) {
        if (explicit_width and options.command != .worker) return r.usage("table needs at least 11 terminal columns; widen the terminal or use --json", .{});
        return r.fail("table needs at least 11 terminal columns; widen the terminal or use --json", .{});
    }
    switch (options.command) {
        .housekeeping => try @import("housekeeping.zig").run(i, options, out),
        .@"local-changes" => {
            if (options.id.len > 0) return writeJSON(out, try @import("local_changes.zig").diff(i, options.id));
            const rows = try @import("local_changes.zig").run(i);
            if (options.json) try writeJSON(out, .{ .status = "ok", .schema = 1, .repositories = rows }) else try @import("local_changes.zig").table(i, rows, options.commits, out);
        },
        .activity => try writeJSON(out, try @import("home_activity.zig").project(i)),
        .tasks => {
            const task = @import("task_replies.zig");
            if (options.task_close) return writeJSON(out, try task.close(i, options.id, options.revision));
            if (options.revision.len != 0) return writeJSON(out, try task.reply(i, options.id, options.revision));
            if (options.id.len != 0) return writeJSON(out, try task.detail(i, options.id));
            if (options.project.len != 0 or options.task.len != 0 or options.needs_you) {
                const all = try @import("overview.zig").run(i, options.task.len != 0);
                const picked = try @import("overview.zig").only(i, all, options.project, options.task, options.needs_you);
                if (options.json) try std.json.Stringify.value(.{ .status = "ok", .schema = 1, .tasks = picked.tasks, .workers = picked.workers }, .{}, out) else try out.writeAll(try @import("views.zig").decisionTable(i, picked.tasks, options.width));
                if (options.json) try out.writeByte('\n');
            } else if (options.json) {
                const result = try tasks.query(i);
                try std.json.Stringify.value(.{ .status = "ok", .ready = result.ready, .active = result.active, .inbox = result.inbox, .workers = try @import("overview.zig").activeWorkers(i, result.active) }, .{ .emit_null_optional_fields = false }, out);
                try out.writeByte('\n');
            } else try out.writeAll(try @import("views.zig").tasksTable(i, options.width));
        },
        .events => {
            const event_mode: events.Mode = if (options.follow) .follow else if (options.wait) .wait else .once;
            try events.run(i, out, event_mode, options.poll, options.include_projects);
        },
        .watch => {
            const count = try @import("watch.zig").run(i, options.interval orelse i.config.watch.interval_seconds orelse 600, options.checks, options.watchdog_interval orelse i.config.watchdog.interval_seconds orelse 3600);
            try writeJSON(out, .{ .checks = count });
        },
        .start => try writeJSON(out, try @import("start.zig").start(i, options.open_app)),
        .status => {
            const result = try @import("start.zig").status(i);
            if (options.json) try writeJSON(out, .{ .status = "ok", .heartbeat = result.heartbeat, .manager = result.manager, .note = result.note, .recorded_manager = result.recorded_manager, .terminal = result.terminal, .terminal_reason = result.terminal_reason }) else try out.writeAll(try @import("views.zig").statusTable(i, result, options.width));
        },
        .intercom => try @import("intercom_client.zig").intercom(i, options.rest, out),
        .worker => switch (options.worker_action) {
            .@"resume", .park => try writeJSON(out, try workers.recover(i, options.name, options.worker_action == .park)),
            .attach => try workers.attach(i, options.attach),
            .exec => try workers.exec(i, options.name, options.claim),
            .launch => try writeJSON(out, try workers.launch(i, options.worker_launch)),
            .list => {
                const seen = try workers.survey(i);
                try workers.checkDeadlines(i, seen.records);
                const items = try workers.observeRecords(i, seen.records, false);
                if (options.json) try writeJSON(out, .{ .status = "ok", .workers = items, .unreadable = seen.unreadable }) else try out.writeAll(try workers.listTable(i, items, seen.unreadable, options.width));
            },
            .stop => try writeJSON(out, try workers.stop(i, options.name, options.keep_tab, options.expected)),
        },
        .note => {
            var buffer: [4096]u8 = undefined;
            var input = std.Io.File.Reader.init(.stdin(), r.io, &buffer);
            const text = try input.interface.allocRemaining(r.a, .unlimited);
            const noted = try reports.note(i, options.project, text, options.note);
            if (options.json) return writeJSON(out, noted);
            try out.print("Added to {s}\nEntry ID: {s}\n", .{ noted.path, noted.entry_id });
            if (!options.open) return;
            // The entry is saved. A failed board must not look like a failed note.
            try out.flush();
            const board: cli.Options = .{ .command = .unread, .project = noted.project, .entry = noted.entry_id, .entry_kind = noted.kind, .open = true, .background = options.background };
            _ = @import("cockpit.zig").open(i, board, out) catch |err| return r.fail("the entry is saved, but its board did not open: {s}. Do not write the note again. Open it with: jeeves unread {s} --entry {s} --open", .{ r.takeDiagnostic(err), noted.project, noted.entry_id });
        },
        .read => try out.writeAll(try reports.archive(i, options)),
        .unread => try out.writeAll(try reports.unread(i, options.project, options.decisions, .{ .needs_you = options.needs_you, .task = options.task, .entry = options.entry }, options.json)),
        .projects => try out.writeAll(if (options.project.len == 0 and !options.needs_you and options.task.len == 0) try reports.projects(i, options.json) else try reports.unread(i, options.project, true, .{ .needs_you = options.needs_you, .task = options.task }, options.json)),
        .report => switch (options.report_action) {
            .read => try writeJSON(out, try reports.report(i, options.project, options.kind)),
            .mark, .reply => try out.writeAll(try reports.change(i, options, if (options.report_action == .reply) try @import("operator_replies.zig").input(r) else null)),
            .pending => try writeJSON(out, .{ .status = "ok", .schema = 1, .replies = try @import("operator_replies.zig").pending(i) }),
            .ack => {
                try @import("operator_replies.zig").ack(i, options.id);
                try writeJSON(out, .{ .status = "ok", .schema = 1, .result = "acknowledged", .id = options.id });
            },
        },
        .overview => try writeJSON(out, try @import("overview.zig").run(i, false)),
        .artifacts, .artifact => try @import("artifacts.zig").run(i, options, out),
        .deputy => try writeJSON(out, try @import("deputies.zig").appoint(i, options.name, options.epics, options.projects)),
        .release => try writeJSON(out, try @import("deputies.zig").release(i, options.name)),
        .brief, .handoff, .home => try @import("coordination.zig").run(i, options.command, options.rest, out),
        .guard => try @import("guard.zig").run(i, options.rest, out),
        .watchdog => {
            if (options.rest.len > 0) return @import("watchdog.zig").feedback(i, options.rest, out);
            try std.json.Stringify.value(try @import("watchdog.zig").dispatch(i), .{ .emit_null_optional_fields = false }, out);
            try out.writeByte('\n');
        },
        .stop => try writeJSON(out, try @import("stop.zig").run(i)),
        .restart => {
            if ((options.finish_pid == 0) != (options.finish_start.len == 0)) return r.usage("internal restart requires both PID and birth evidence", .{});
            try writeJSON(out, try @import("restart.zig").run(i, options.finish_pid, options.finish_start));
        },
        .help, .version, .update, .doctor, .init, .plugin, .skill, .prompt, .intake, .new => unreachable,
    }
}

pub fn main(init: std.process.Init) void {
    const timer = @import("runtime.zig").Timer.start(init.io);
    const args = init.minimal.args.toSlice(init.arena.allocator()) catch std.process.exit(1);
    const notice = @import("update_notice.zig");
    if (args.len == 2 and std.mem.eql(u8, args[1], notice.worker_arg)) return notice.worker(init, version);
    if (notice.eligible(args[1..])) notice.print(init, version);
    @import("entry.zig").timedMain(init, "jeeves", run, timer);
}
