// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const Runtime = @import("runtime.zig").Runtime;
const state = @import("state.zig");
const start = @import("start.zig");
const host = @import("terminal_host.zig");
const agents = @import("agents.zig");
const table = @import("table.zig");

const eql = std.mem.eql;

pub const LaunchOptions = struct {
    review: ?struct { persona: []const u8, coordinator: []const u8, dirs: []const []const u8 } = null,
    title: ?[]const u8 = null,
    session: ?[]const u8 = null,
    name: []const u8 = "",
    task: []const u8 = "",
    cwd: []const u8 = "",
    brief: []const u8 = "",
    prompt: []const u8 = "",
    read_only: bool = false,
};

pub const Receipt = struct {
    title: []const u8 = "",
    name: []const u8 = "",
    task_id: []const u8 = "",
    coordinator: []const u8 = "",
    cwd: []const u8 = "",
    brief: []const u8 = "",
    read_only: bool = false,
    phase: []const u8 = "",
    agent: agents.Agent = .{},
    agent_session_id: []const u8 = "",
    terminal: host.Ownership = .{},
    session_id: []const u8 = "",
    window_id: []const u8 = "",
    block_id: []const u8 = "",
    started_at: f64 = 0,
    command_started_at: ?f64 = null,
    command_finished_at: ?f64 = null,
    elapsed_ms: ?i64 = null,
    dispatch_started_at: ?f64 = null,
    dispatch_finished_at: ?f64 = null,
    dispatch_elapsed_ms: ?i64 = null,
    receipt_published_at: ?f64 = null,
    note: []const u8 = "",
};

pub const Listed = struct {
    title: []const u8,
    name: []const u8,
    task_id: []const u8,
    coordinator: []const u8,
    cwd: []const u8,
    read_only: bool,
    phase: []const u8,
    live: []const u8,
    session_id: []const u8,
    window_id: []const u8,
    block_id: []const u8,
    agent: agents.Agent,
    started_at: f64,
};

pub const StopResult = struct {
    name: []const u8,
    phase: []const u8,
    pid: i32 = 0,
    session_id: []const u8 = "",
    window_id: []const u8 = "",
    block_id: []const u8 = "",
    tab_closed: bool = false,
    note: []const u8,
};

pub fn validName(r: *Runtime, name: []const u8) !void {
    if (name.len >= 1 and name.len <= 48 and (std.ascii.isLower(name[0]) or std.ascii.isDigit(name[0]))) {
        for (name) |c| {
            if (!std.ascii.isLower(c) and !std.ascii.isDigit(c) and c != '-' and c != '_') {
                return r.usage("invalid worker name: use 1-48 lowercase letters, digits, hyphens, or underscores, starting with a letter or digit", .{});
            }
        }
        return;
    }
    return r.usage("invalid worker name: use 1-48 lowercase letters, digits, hyphens, or underscores, starting with a letter or digit", .{});
}

fn runsDir(i: Instance) ![]const u8 {
    return i.r.path(&.{ i.base_state, "workers", "runs" });
}

fn receiptPath(i: Instance, name: []const u8) ![]const u8 {
    return i.r.path(&.{ i.base_state, "workers", "runs", try std.mem.concat(i.r.a, u8, &.{ name, ".json" }) });
}

pub fn loadAll(i: Instance) ![]Receipt {
    const r = i.r;
    const dir_path = try runsDir(i);
    var dir = std.Io.Dir.cwd().openDir(r.io, dir_path, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return &.{},
        else => return r.failPath("open", dir_path, err),
    };
    defer dir.close(r.io);
    var names: std.array_list.Managed([]const u8) = .init(r.a);
    var it = dir.iterate();
    while (try it.next(r.io)) |entry| {
        if (entry.kind == .file and std.mem.endsWith(u8, entry.name, ".json")) {
            try names.append(try r.a.dupe(u8, entry.name));
        }
    }
    std.mem.sort([]const u8, names.items, {}, @import("vcs.zig").less);
    var result: std.array_list.Managed(Receipt) = .init(r.a);
    for (names.items) |name| {
        const bytes = (try r.read(try r.path(&.{ dir_path, name }))) orelse continue;
        const rec = r.json(Receipt, bytes) catch continue;
        if (rec.name.len > 0) try result.append(rec);
    }
    return result.items;
}

fn windowForPane(session: host.Session, block_id: []const u8) ?[]const u8 {
    for (session.windows) |w| {
        for (w.layers) |layer| for (layer.blocks) |b| {
            if (eql(u8, b.block_id, block_id)) return w.window_id;
        };
    }
    return null;
}

fn panePresent(session: host.Session, window_id: []const u8, block_id: []const u8) bool {
    return eql(u8, windowForPane(session, block_id) orelse return false, window_id);
}

fn projectLabel(cwd: []const u8) []const u8 {
    const base = std.fs.path.basename(cwd);
    const parent = std.fs.path.basename(std.fs.path.dirname(cwd) orelse return base);
    if (parent.len > 0 and std.mem.startsWith(u8, base, parent) and
        base.len > parent.len + 1 and base[parent.len] == '.') return parent;
    return base;
}

test "derive project session label from the working directory" {
    for ([_][]const u8{ "/repos/atlas/atlas.root", "/repos/atlas/atlas.review", "/repos/atlas", "/repos/atlas/atlas2.review", "/repos/atlas.v2" }, [_][]const u8{ "atlas", "atlas", "atlas", "atlas2.review", "atlas.v2" }) |cwd, label|
        try std.testing.expectEqualStrings(label, projectLabel(cwd));
}

fn validateLabel(r: *Runtime, flag: []const u8, label: []const u8) !void {
    if (std.mem.trim(u8, label, " ").len == 0 or label[0] == '-') return r.usage("{s} needs a nonblank label that does not start with '-'", .{flag});
    for (label) |c| if (std.ascii.isControl(c)) return r.usage("{s} cannot contain control characters", .{flag});
}

pub fn launch(i: Instance, opts: LaunchOptions) !Receipt {
    const r = i.r;
    const command = r.command_timer orelse @import("runtime.zig").Timer.start(r.io);
    r.report_timing = true;
    try validName(r, opts.name);
    if (std.mem.trim(u8, opts.task, " \t\r\n").len == 0) return r.usage("--task is required", .{});
    if (opts.cwd.len == 0) return r.usage("--cwd is required", .{});
    if (opts.brief.len == 0) return r.usage("--brief is required", .{});
    const title = opts.title orelse opts.name;
    try validateLabel(r, "--title", title);
    if (eql(u8, title, i.main_manager_tab) or eql(u8, title, "Jeeves watchdog") or std.mem.startsWith(u8, title, i.config.rex.deputy_tab_prefix)) {
        return r.fail("worker title conflicts with a reserved coordinator or watchdog tab label", .{});
    }
    if (agents.executable(i.config, i.config.agents.worker.program).len == 0) return r.fail("worker executable is required", .{});
    const caller_cwd = try std.process.currentPathAlloc(r.io, r.a);
    const cwd = try r.realPath(try @import("instance.zig").resolvePath(r, caller_cwd, opts.cwd));
    const cwd_st = std.Io.Dir.cwd().statFile(r.io, cwd, .{}) catch |err| return r.failPath("stat", cwd, err);
    if (cwd_st.kind != .directory) return r.fail("worker cwd must be a directory: {s}", .{cwd});
    const brief = try r.realPath(try @import("instance.zig").resolvePath(r, caller_cwd, opts.brief));
    const brief_st = std.Io.Dir.cwd().statFile(r.io, brief, .{}) catch |err| return r.failPath("stat", brief, err);
    if (brief_st.kind != .file) return r.fail("worker brief must be a regular file: {s}", .{brief});

    const held = try state.lock(r, try r.path(&.{ i.base_state, "workers.lock" }), true);
    defer held.close(r.io);
    const terminal = try host.mutation(i);
    const rex = eql(u8, terminal.owned.backend, "rex");
    if (!rex and opts.session != null) return r.fail("--session selects a Rex session only", .{});
    const label = if (rex) opts.session orelse projectLabel(cwd) else i.config.rex.session_label;
    try validateLabel(r, "--session", label);
    const sessions = try terminal.groups();
    var sid: []const u8 = "";
    for (sessions) |s| if (eql(u8, s.label, label)) {
        if (sid.len != 0) return r.fail("multiple sessions named '{s}'; choose a unique --session label", .{label});
        if (s.session_id.len == 0) return r.fail("session '{s}' has no ID", .{label});
        sid = s.session_id;
    };
    if (!rex and sid.len == 0) return r.fail("run start first: expected a coordination workspace", .{});
    const existing = try loadAll(i);
    for (existing) |rec| {
        if (!eql(u8, rec.name, opts.name) and (opts.read_only or rec.read_only or !eql(u8, rec.cwd, cwd))) continue;
        if (!rec.terminal.same(terminal.owned)) return r.fail("worker {s} belongs to another terminal; inspect its receipt", .{rec.name});
        const live = for (sessions) |s| {
            if (rec.block_id.len > 0 and eql(u8, rec.session_id, s.session_id))
                break panePresent(try terminal.snapshot(rec.session_id), rec.window_id, rec.block_id);
        } else false;
        const launching = eql(u8, rec.phase, "launching");
        if (eql(u8, rec.name, opts.name) and (live or launching)) {
            return r.fail("worker {s} already has an active or unconfirmed launch (pane {s}); inspect or stop it first", .{ rec.name, rec.block_id });
        }
        if (!opts.read_only and !rec.read_only and eql(u8, rec.cwd, cwd) and (live or launching)) {
            return r.fail("working copy {s} already has an editing worker {s} (pane {s}); use --read-only or stop it first", .{ cwd, rec.name, rec.block_id });
        }
    }
    var random: [16]u8 = undefined;
    try r.io.randomSecure(&random);
    const raw_id = std.fmt.bytesToHex(random, .lower);
    const agent_session_id = try i.config.agents.worker.sessionID(r, try std.mem.concat(r.a, u8, &.{ "jeeves-worker-", &raw_id }));
    const prompt = if (opts.prompt.len > 0) opts.prompt else try std.fmt.allocPrint(r.a, "Read the task brief at {s} and follow it.", .{brief});

    var receipt: Receipt = .{
        .name = opts.name,
        .title = title,
        .task_id = opts.task,
        .coordinator = if (opts.review) |job| job.coordinator else i.config.identity.name,
        .cwd = cwd,
        .brief = brief,
        .read_only = opts.read_only,
        .phase = "launching",
        .agent = agents.selected(i.config.agents.worker),
        .agent_session_id = agent_session_id,
        .terminal = terminal.owned,
        .session_id = sid,
        .command_started_at = command.started_at,
        .started_at = r.now(),
        .note = "Launch intent; no terminal creation has been confirmed.",
    };
    const path = try receiptPath(i, opts.name);
    try state.atomicJSON(r, path, receipt);

    var worker_context = i;
    if (opts.review) |job| worker_context.config.identity.name = job.coordinator;
    const rules_dir = if (eql(u8, i.config.agents.worker.program, "agy"))
        try agents.writeRules(r, try r.path(&.{ i.base_state, "workers", "agy", opts.name }), try std.mem.concat(r.a, u8, &.{ try agents.agyWorkerInstructions(worker_context), if (opts.read_only) "\n" ++ agents.inspection_rules else "" }))
    else
        "";
    const payload = try std.mem.concat(r.a, []const u8, &.{
        try @import("process.zig").terminalEnv(r),
        if (opts.review) |job| &.{ try std.mem.concat(r.a, u8, &.{ "REM_PERSONA=", job.persona }), try std.mem.concat(r.a, u8, &.{ "JEEVES_BIN=", try std.process.executablePathAlloc(r.io, r.a) }) } else &.{},
        try agents.workerArgvWithRules(worker_context, i.config.agents.worker, opts.name, agent_session_id, prompt, .{ .rules_dir = rules_dir, .read_only = opts.read_only, .extra_dirs = if (opts.review) |job| job.dirs else &.{} }),
    });
    const dispatch = @import("runtime.zig").Timer.start(r.io);
    receipt.dispatch_started_at = dispatch.started_at;
    var created = try terminal.launch(.{ .group = sid, .group_label = label, .label = title, .cwd = cwd, .argv = payload });
    receipt.dispatch_elapsed_ms = dispatch.elapsed(r.io);
    receipt.dispatch_finished_at = r.now();
    if (sid.len == 0) {
        if (created.session_id.len == 0 or created.initial_windows.len != 1) return r.fail("ambiguous new worker session; inspect before retrying", .{});
        receipt.session_id = created.session_id;
        created.block_ids = created.initial_windows[0].block_ids;
        if (created.block_ids.len == 1 and created.block_ids[0].len > 0) {
            const snapshot = try terminal.snapshot(created.session_id);
            created.window_id = windowForPane(snapshot, created.block_ids[0]) orelse "";
        }
    }
    if (created.window_id.len == 0 or created.block_ids.len != 1 or created.block_ids[0].len == 0) {
        return r.fail("ambiguous worker launch for {s}; inspect before retrying", .{opts.name});
    }
    receipt.phase = "launched";
    receipt.window_id = created.window_id;
    receipt.block_id = created.block_ids[0];
    receipt.note = "Terminal host confirmed worker dispatch; inspect worker output and commits before accepting work.";
    receipt.receipt_published_at = r.now();
    receipt.command_finished_at = receipt.receipt_published_at;
    receipt.elapsed_ms = command.elapsed(r.io);
    try state.atomicJSON(r, path, receipt);
    return receipt;
}

pub fn list(i: Instance) ![]Listed {
    const r = i.r;
    const records = try loadAll(i);
    if (records.len == 0) return &.{};
    var snapshots = std.StringHashMap(host.Session).init(r.a);
    const terminal: ?host.Host = blk: {
        const guard = r.guardDiagnostic();
        defer guard.deinit();
        break :blk host.read(i) catch null;
    };
    var out: std.array_list.Managed(Listed) = .init(r.a);
    for (records) |rec| {
        var live: []const u8 = "unknown";
        if (eql(u8, rec.phase, "launching") or rec.block_id.len == 0) {
            live = "unconfirmed";
        } else if (terminal) |term| if (rec.terminal.same(term.owned)) {
            const snap: ?host.Session = if (snapshots.get(rec.session_id)) |cached| cached else blk: {
                const guard = r.guardDiagnostic();
                defer guard.deinit();
                const s = term.snapshot(rec.session_id) catch break :blk null;
                try snapshots.put(rec.session_id, s);
                break :blk s;
            };
            if (snap) |s| {
                live = if (panePresent(s, rec.window_id, rec.block_id)) "running" else "pane-gone";
            }
        };
        try out.append(.{
            .title = rec.title,
            .name = rec.name,
            .task_id = rec.task_id,
            .coordinator = rec.coordinator,
            .cwd = rec.cwd,
            .read_only = rec.read_only,
            .phase = rec.phase,
            .live = live,
            .session_id = rec.session_id,
            .window_id = rec.window_id,
            .block_id = rec.block_id,
            .agent = rec.agent,
            .started_at = rec.started_at,
        });
    }
    return out.items;
}

pub fn listTable(i: Instance, items: []const Listed, width: usize) ![]const u8 {
    const a = i.r.a;
    if (items.len == 0) return "No recorded workers.\n";
    var rows: std.array_list.Managed([]const []const u8) = .init(a);
    for (items) |item| {
        const row = try a.alloc([]const u8, 6);
        row[0] = try table.cell(a, item.name);
        row[1] = try table.cell(a, item.task_id);
        row[2] = try table.cell(a, item.live);
        row[3] = try table.cell(a, if (item.read_only) "ro" else "rw");
        row[4] = try table.cell(a, item.coordinator);
        row[5] = try table.cell(a, item.cwd);
        try rows.append(row);
    }
    var output: std.Io.Writer.Allocating = .init(a);
    try table.render(a, &.{ "WORKER", "TASK", "LIVE", "MODE", "COORDINATOR", "CWD" }, rows.items, width, 5, &.{ 0, 2, 3 }, &output.writer);
    return output.written();
}

fn isShellProgram(program: []const u8) bool {
    const base = std.mem.trimStart(u8, std.fs.path.basename(program), "-");
    for ([_][]const u8{ "sh", "bash", "zsh", "fish", "dash", "ksh", "csh", "tcsh" }) |s| {
        if (eql(u8, base, s)) return true;
    }
    return false;
}

fn clearReceipt(i: Instance, rec: Receipt, name: []const u8, path: []const u8) !void {
    if (eql(u8, rec.agent.program, "agy")) try std.Io.Dir.cwd().deleteTree(i.r.io, try i.r.path(&.{ i.base_state, "workers/agy", name }));
    std.Io.Dir.cwd().deleteFile(i.r.io, path) catch |err| switch (err) {
        error.FileNotFound => {},
        else => return i.r.failPath("remove", path, err),
    };
}
pub fn stop(i: Instance, name: []const u8, keep_tab: bool) !StopResult {
    const r = i.r;
    try validName(r, name);
    const held = try state.lock(r, try r.path(&.{ i.base_state, "workers.lock" }), true);
    defer held.close(r.io);
    const path = try receiptPath(i, name);
    const bytes = (try r.read(path)) orelse return r.fail("no recorded worker named {s}", .{name});
    const rec = try r.json(Receipt, bytes);
    if (rec.block_id.len > 0 and eql(u8, host.callerPane(i), rec.block_id)) {
        return r.fail("worker stop cannot run inside the worker's own pane", .{});
    }
    var pane_found = false;
    var extra_panes = false;
    const terminal = try host.read(i);
    if (!rec.terminal.same(terminal.owned)) return r.fail("worker belongs to another terminal; refusing to stop it", .{});
    if (rec.session_id.len > 0 and rec.block_id.len > 0) {
        const snap: ?host.Session = blk: {
            const guard = r.guardDiagnostic();
            defer guard.deinit();
            break :blk terminal.snapshot(rec.session_id) catch null;
        };
        if (snap) |s| {
            for (s.windows) |w| if (eql(u8, w.window_id, rec.window_id)) {
                var count: usize = 0;
                for (w.layers) |layer| for (layer.blocks) |b| {
                    count += 1;
                    if (eql(u8, b.block_id, rec.block_id)) pane_found = true;
                };
                if (pane_found and count != 1) extra_panes = true;
            };
        }
    }
    if (!pane_found) {
        try clearReceipt(i, rec, name, path);
        return .{
            .name = name,
            .phase = "cleared",
            .session_id = rec.session_id,
            .window_id = rec.window_id,
            .block_id = rec.block_id,
            .note = "Worker pane is already gone; removed its stale receipt.",
        };
    }
    if (extra_panes) return r.fail("worker tab contains other panes; refusing to stop unrelated work", .{});
    var terminated_pid: i32 = 0;
    const fg: ?host.Snapshot = blk: {
        const guard = r.guardDiagnostic();
        defer guard.deinit();
        break :blk terminal.foreground(rec.session_id, rec.block_id) catch null;
    };
    if (fg) |observed| {
        const p = observed.foreground;
        const prog = if (p.argv0.len > 0) p.argv0 else p.name;
        if (p.pid > 1 and !isShellProgram(prog) and start.managerAlive(i, p.pid)) {
            terminated_pid = p.pid;
            std.posix.kill(p.pid, .TERM) catch {};
            const deadline = r.now() + (i.config.restart.timeout_seconds orelse 30);
            while (start.managerAlive(i, p.pid)) {
                if (r.now() >= deadline) return r.fail("worker process {d} did not exit before timeout; inspect the tab", .{p.pid});
                try std.Io.sleep(r.io, .fromMilliseconds(50), .awake);
            }
        }
    }
    var closed = false;
    var note: []const u8 = if (terminated_pid > 0) "Terminated the worker and removed its receipt." else "Worker process was already exited; removed its receipt.";
    if (!keep_tab) {
        (try host.mutation(i)).closeTab(rec.session_id, rec.window_id, rec.block_id) catch |err| {
            note = try std.fmt.allocPrint(r.a, "{s} Could not close the tab: {s}", .{ note, r.takeDiagnostic(err) });
            closed = false;
        };
        if (std.mem.indexOf(u8, note, "Could not close") == null) closed = true;
    }
    try clearReceipt(i, rec, name, path);
    return .{
        .name = name,
        .phase = "stopped",
        .pid = terminated_pid,
        .session_id = rec.session_id,
        .window_id = rec.window_id,
        .block_id = rec.block_id,
        .tab_closed = closed,
        .note = note,
    };
}
