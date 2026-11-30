// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const host = @import("terminal_host.zig");
const herdr = @import("terminal_herdr.zig");
const state = @import("state.zig");
const quote = @import("template.zig").shellQuote;
const eql = std.mem.eql;
pub const Record = struct { token: []const u8 = "", phase: []const u8 = "", terminal: host.Ownership = .{}, group: []const u8 = "", tab: []const u8 = "", pane: []const u8 = "", launcher: []const u8 = "", marker: []const u8 = "", pid: ?i32 = null };
fn persist(i: Instance, record: Record, path: []const u8) !void {
    try state.atomicJSON(i.r, path, record);
    try state.atomicJSON(i.r, try i.r.path(&.{ i.base_state, "terminal-pending.json" }), record);
}
pub fn checkPending(i: Instance) !void {
    const prior: Record = if (try i.r.read(try i.r.path(&.{ i.base_state, "terminal-pending.json" }))) |b| try i.r.json(Record, b) else .{};
    if (prior.token.len != 0 and !eql(u8, prior.phase, "dispatched")) return i.r.fail("unresolved Herdr launch; inspect terminal-pending.json and its known IDs before retrying", .{});
}
fn shellAdmission(i: Instance, socket: []const u8, ref: []const u8, tab: []const u8, pane: []const u8) !void {
    const Race = union(enum) { result: anyerror!void, timeout: std.Io.Cancelable!void };
    var buffer: [2]Race = undefined;
    var select = std.Io.Select(Race).init(i.r.io, &buffer);
    defer select.cancelDiscard();
    try select.concurrent(.timeout, std.Io.sleep, .{ i.r.io, std.Io.Duration.fromSeconds(3), .awake });
    select.async(.result, observeShell, .{ i, socket, ref, tab, pane });
    switch (try select.await()) {
        .result => |result| try result,
        .timeout => {
            // Canceled child capture can set a diagnostic while it unwinds.
            // Finish that cleanup before choosing the admission failure text.
            select.cancelDiscard();
            return i.r.fail("Herdr shell is not observably idle; no input sent", .{});
        },
    }
}
fn observeShell(i: Instance, socket: []const u8, ref: []const u8, tab: []const u8, pane: []const u8) !void {
    const r = i.r;
    const shell = try @import("detection.zig").loginShell(r);
    var supported = false;
    for ([_][]const u8{ "fish", "bash", "zsh", "sh" }) |s| {
        if (eql(u8, std.fs.path.basename(shell.path), s)) supported = true;
    }
    if (!supported) return r.fail("unsupported Herdr login shell", .{});
    const expected = try r.realPath(shell.path);
    const deadline = r.now() + 3;
    var pid: i32 = 0;
    var stable: u8 = 0;
    var observation: usize = 0;
    while (stable < 2) : (observation += 1) {
        if (observation > 0) try std.Io.sleep(r.io, .fromMilliseconds(100), .awake);
        if (r.now() > deadline) return r.fail("Herdr shell is not observably idle; no input sent", .{});
        if (!eql(u8, (try herdr.pane(i, socket, ref, pane)).tab_id, tab)) return r.fail("Herdr shell changed tabs; no input sent", .{});
        const p = try herdr.processInfo(i, socket, ref, pane);
        if (p.shell_pid <= 1 or p.foreground_process_group_id != p.shell_pid or p.foreground_processes.len != 1 or p.foreground_processes[0].pid != p.shell_pid or (pid != 0 and p.shell_pid != pid)) {
            pid = 0;
            stable = 0;
            continue;
        }
        pid = p.shell_pid;
        const id = try std.fmt.allocPrint(r.a, "{d}", .{pid});
        const mapped = @import("process.zig").commandFor(r, i.root, &.{ "/usr/sbin/lsof", "-a", "-p", id, "-d", "txt", "-Fn" }, 3) catch return r.fail("cannot establish Herdr shell executable with lsof; no input sent", .{});
        var lines = std.mem.splitScalar(u8, mapped, '\n');
        var path: []const u8 = "";
        while (lines.next()) |line| if (std.mem.startsWith(u8, line, "n/")) {
            path = line[1..];
            break;
        };
        const executable = std.Io.Dir.cwd().realPathFileAlloc(r.io, path, r.a) catch return r.fail("Herdr shell does not match the account login shell; no input sent", .{});
        if (!eql(u8, executable, expected)) return r.fail("Herdr shell does not match the account login shell; no input sent", .{});
        const args = try i.command("/bin/ps", &.{ "-p", id, "-o", "args=" });
        var fields = std.mem.tokenizeAny(u8, args, " \t\r\n");
        const first = fields.next() orelse return r.fail("Herdr login-mode evidence is missing; no input sent", .{});
        var login = std.mem.startsWith(u8, std.fs.path.basename(first), "-");
        while (fields.next()) |arg| if (eql(u8, arg, "-l") or eql(u8, arg, "--login")) {
            login = true;
        };
        if (!login) return r.fail("Herdr shell is not a proven login shell; no input sent", .{});
        stable += 1;
    }
}
pub fn launch(i: Instance, socket: []const u8, spec: host.Launch) !host.Created {
    const r = i.r;
    const held = try state.lock(r, try r.path(&.{ i.base_state, "terminal-launch.lock" }), true);
    defer held.close(r.io);
    try checkPending(i);
    const token = try herdr.token(i);
    const dir = try i.state(try std.mem.concat(r.a, u8, &.{ "terminal-launches/", token }));
    var record: Record = .{ .token = token, .phase = "creating", .terminal = .{ .backend = "herdr", .server = try std.mem.concat(r.a, u8, &.{ "unix://", socket }) }, .group = spec.group, .launcher = try r.path(&.{ dir, "launch" }), .marker = try r.path(&.{ dir, "started" }) };
    const path = try r.path(&.{ dir, "launch.json" });
    try persist(i, record, path);
    errdefer {
        const original = r.diagnostic orelse "launch failed";
        record.phase = "dispatch-unconfirmed";
        var detail = original;
        persist(i, record, path) catch |err| {
            detail = std.fmt.allocPrint(r.a, "{s}; could not persist launch evidence: {s}", .{ original, r.diagnostic orelse @import("errors.zig").reason(err) }) catch original;
        };
        r.diagnostic = std.fmt.allocPrint(r.a, "Herdr dispatch unconfirmed (group {s}, tab {s}, pane {s}); inspect {s}; never blindly retry: {s}", .{ record.group, record.tab, record.pane, path, detail }) catch original;
    }
    var result: herdr.Result = undefined;
    if (spec.group.len == 0) {
        result = try herdr.cli(i, socket, "cli:workspace:create", "workspace_created", &.{ "workspace", "create", "--cwd", spec.cwd, "--label", spec.group_label, "--no-focus" });
        if (result.workspace.workspace_id.len == 0) return r.fail("ambiguous workspace creation", .{});
        record.group = try herdr.group(i, socket, result.workspace.workspace_id);
    } else {
        result = try herdr.cli(i, socket, "cli:tab:create", "tab_created", &.{ "tab", "create", "--workspace", try herdr.ungroup(i, socket, spec.group), "--cwd", spec.cwd, "--label", spec.label, "--no-focus" });
    }
    record.tab = result.tab.tab_id;
    record.pane = result.root_pane.pane_id;
    record.phase = "shell-created";
    try persist(i, record, path);
    const group = try herdr.ungroup(i, socket, record.group);
    if (record.tab.len == 0 or record.pane.len == 0 or !eql(u8, result.tab.workspace_id, group) or !eql(u8, result.root_pane.workspace_id, group) or !eql(u8, result.root_pane.tab_id, record.tab) or result.tab.pane_count != 1) return r.fail("ambiguous shell location", .{});
    if (spec.group.len == 0) _ = try herdr.cli(i, socket, "cli:tab:rename", "tab_info", &.{ "tab", "rename", record.tab, spec.label });
    try shellAdmission(i, socket, record.group, record.tab, record.pane);
    if (spec.argv.len == 0 or !eql(u8, spec.argv[0], "/usr/bin/env")) return r.fail("launcher requires the sanitized terminal payload", .{});
    var script: std.Io.Writer.Allocating = .init(r.a);
    try script.writer.writeAll("#!/bin/bash\numask 077\nfor key in \"${!PI_INTERCOM_@}\"; do unset \"$key\"; done\nunset PI_SESSION_ID PI_SESSION_FILE PI_PARENT_SESSION_ID CLAUDECODE JEEVES_DEPUTY\n");
    try script.writer.print("printf '%s %s\\n' {s} \"$$\" > {s} || exit 1\nexec", .{ try quote(r, token), try quote(r, record.marker) });
    for (spec.argv) |arg| {
        if (std.mem.indexOfScalar(u8, arg, 0) != null) return r.fail("launcher argument contains NUL", .{});
        try script.writer.print(" {s}", .{try quote(r, arg)});
    }
    try script.writer.writeByte('\n');
    try state.atomicBytes(r, record.launcher, script.written());
    const f = std.Io.Dir.cwd().openFile(r.io, record.launcher, .{}) catch |err| return r.failPath("open", record.launcher, err);
    defer f.close(r.io);
    try f.setPermissions(r.io, .fromMode(0o700));
    record.phase = "submitting";
    try persist(i, record, path);
    _ = try herdr.output(i, socket, &.{ "pane", "run", record.pane, try quote(r, record.launcher) });
    const deadline = r.now() + 3;
    while (true) {
        if (try r.read(record.marker)) |bytes| {
            var fields = std.mem.tokenizeAny(u8, bytes, " \t\r\n");
            const key = fields.next() orelse "";
            const pid = std.fmt.parseInt(i32, fields.next() orelse "", 10) catch 0;
            if (fields.next() == null and eql(u8, key, token) and pid > 1) {
                record.pid = pid;
                break;
            }
        }
        if (r.now() > deadline) return r.fail("launcher started marker not observed", .{});
        try std.Io.sleep(r.io, .fromMilliseconds(20), .awake);
    }
    record.phase = "dispatched";
    try persist(i, record, path);
    var created: host.Created = .{ .session_id = record.group, .window_id = record.tab, .block_ids = try r.a.dupe([]const u8, &.{record.pane}) };
    if (spec.group.len == 0) {
        created.initial_windows = try r.a.alloc(@typeInfo(@TypeOf(created.initial_windows)).pointer.child, 1);
        created.initial_windows[0] = .{ .block_ids = created.block_ids };
    }
    created.raw = try r.json(std.json.Value, try std.json.Stringify.valueAlloc(r.a, .{ .terminal = record.terminal, .session_id = record.group, .window_id = record.tab, .block_ids = created.block_ids, .phase = "dispatched" }, .{}));
    return created;
}
