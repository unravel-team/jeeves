// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const state = @import("state.zig");
const process = @import("process.zig");
const template = @import("template.zig");
const Heartbeat = @import("watch.zig").Heartbeat;
const host = @import("terminal_host.zig");

pub const Receipt = struct {
    terminal: host.Ownership = .{},
    phase: []const u8 = "",
    session_id: []const u8 = "",
    window_id: []const u8 = "",
    block_id: []const u8 = "",
    cwd: []const u8 = "",
    pid: i32 = 0,
    started_at: f64 = 0,
    note: []const u8 = "",
    pub fn jsonStringify(v: Receipt, j: *std.json.Stringify) !void {
        try j.beginObject();
        inline for (@typeInfo(Receipt).@"struct".field_names) |field| {
            const value = @field(v, field);
            const omitted = if (@TypeOf(value) == []const u8) value.len == 0 and !(std.mem.eql(u8, field, "phase") or std.mem.eql(u8, field, "cwd") or std.mem.eql(u8, field, "note")) else if (@TypeOf(value) == host.Ownership) false else value == 0;
            if (!omitted) {
                try j.objectField(field);
                try j.write(value);
            }
        }
        try j.endObject();
    }
};
const Inspection = struct { sid: []const u8 = "", manager: ?Receipt = null };
pub const Status = struct { heartbeat: ?Heartbeat, manager: ?Receipt, note: []const u8 = "Manager status uses live terminal evidence; receipts alone are not liveness proof.", recorded_manager: ?Receipt, terminal: host.Ownership, terminal_reason: []const u8 };

pub fn alive(pid: i32) bool {
    if (pid <= 0) return false;
    std.posix.kill(pid, @fromBackingInt(0)) catch |err| return err == error.PermissionDenied;
    return true;
}
pub fn managerAlive(i: Instance, pid: i32) bool {
    if (!alive(pid)) return false;
    // A zombie still has a PID and passes kill(pid, 0), but it cannot run.
    // Keep the positive kill result if ps fails or cannot establish a state.
    var buf: [16]u8 = undefined;
    const id = std.fmt.bufPrint(&buf, "{d}", .{pid}) catch unreachable;
    const a = std.heap.smp_allocator;
    const ps = std.process.run(a, i.r.io, .{
        .argv = &.{ "/bin/ps", "-p", id, "-o", "stat=" },
        .stdout_limit = .limited(1024),
        .stderr_limit = .limited(1024),
        .timeout = .{ .duration = .{ .raw = .fromSeconds(1), .clock = .awake } },
    }) catch return true;
    defer a.free(ps.stdout);
    defer a.free(ps.stderr);
    if (ps.term != .exited or ps.term.exited != 0) return true;
    return !std.mem.startsWith(u8, std.mem.trimStart(u8, ps.stdout, " \t"), "Z");
}
/// Pi runs under Node on some installations. The interpreter name alone is not
/// manager evidence: require the live, scoped Jeeves watcher as its direct child.
pub fn managerProgramMatches(i: Instance, program: []const u8, pid: i32, sid: []const u8, tab: []const u8, block: []const u8) !bool {
    const eq = std.mem.eql;
    const base = std.fs.path.basename(program);
    const configured = i.config.agents.manager.program;
    if (eq(u8, base, std.fs.path.basename(@import("agents.zig").executable(i.config, configured)))) return true;
    if (!eq(u8, configured, "pi") or !(eq(u8, base, "node") or eq(u8, base, "bun")) or pid <= 1) return false;
    const h = try i.r.json(Heartbeat, (try i.r.read(try i.state("heartbeat.json"))) orelse return false);
    const terminal = (try host.selection(i)).terminal;
    if (!h.enabled or !h.terminal.same(terminal) or !eq(u8, sid, h.session_id) or !eq(u8, block, h.block_id) or (eq(u8, terminal.backend, "herdr") and !eq(u8, tab, h.tab_id)) or h.pid <= 1) return false;
    const watcher = try std.fmt.allocPrint(i.r.a, "{d}", .{h.pid});
    const proof = std.mem.trim(u8, i.command("/bin/ps", &.{ "-p", watcher, "-o", "ppid=", "-o", "comm=" }) catch return false, " \t\r\n");
    const at = std.mem.indexOfAny(u8, proof, " \t") orelse return false;
    const parent = std.fmt.parseInt(i32, proof[0..at], 10) catch return false;
    return parent == pid and eq(u8, std.mem.trimStart(u8, proof[at..], " \t"), try std.process.executablePathAlloc(i.r.io, i.r.a));
}
pub fn inspect(i: Instance) !Inspection {
    const terminal = try host.read(i);
    const listing = try terminal.groups();
    var sid: []const u8 = "";
    for (listing) |s| if (std.mem.eql(u8, s.label, i.config.rex.session_label)) {
        if (sid.len != 0) return i.r.fail("multiple {s} sessions named {s}; ask the operator which to use", .{ host.name(i), try std.json.Stringify.valueAlloc(i.r.a, i.config.rex.session_label, .{}) });
        sid = s.session_id;
    };
    if (sid.len == 0) return .{};
    const s = try terminal.snapshot(sid);
    var found: ?Receipt = null;
    const manager_program = i.config.agents.manager.program;
    for (s.windows) |w| {
        // Filter by manager tab label before probing pane foreground processes so
        // unrelated worker/deputy/interview tabs never cause N+1 probes or abort inspection.
        if (!std.mem.eql(u8, w.label, i.config.rex.manager_tab)) continue;
        for (w.layers) |layer| for (layer.blocks) |block| {
            const p = try terminal.foreground(sid, block.block_id);
            if (std.mem.eql(u8, p.location.terminal.backend, "herdr") and !std.mem.eql(u8, p.location.tab, w.window_id)) return i.r.fail("manager pane changed tabs during observation", .{});
            if (!try managerProgramMatches(i, p.foreground.argv0, p.foreground.pid, sid, w.window_id, block.block_id) or !std.mem.eql(u8, p.foreground.cwd, i.root)) continue;
            if (found != null) return i.r.fail("multiple matching managers; ask the operator which to use", .{});
            found = .{
                .phase = try std.mem.concat(i.r.a, u8, &.{ "existing-unmanaged-", manager_program }),
                .session_id = sid,
                .window_id = w.window_id,
                .block_id = block.block_id,
                .cwd = i.root,
                .pid = p.foreground.pid,
                .note = "Reused existing manager; no input sent and no duplicate launched.",
            };
        };
    }
    if (found) |*manager| {
        const h: Heartbeat = if (try i.r.read(try i.state("heartbeat.json"))) |bytes| try i.r.json(Heartbeat, bytes) else .{};
        const selected = (try host.selection(i)).terminal;
        manager.terminal = selected;
        if (h.enabled and h.terminal.same(selected) and std.mem.eql(u8, h.session_id, sid) and std.mem.eql(u8, h.block_id, manager.block_id) and (!std.mem.eql(u8, selected.backend, "herdr") or std.mem.eql(u8, h.tab_id, manager.window_id)) and managerAlive(i, h.pid)) manager.phase = "running";
    }
    return .{ .sid = sid, .manager = found };
}
fn validate(i: Instance) !void {
    _ = try host.selection(i);
    const prog = i.config.agents.manager.program;
    if (@import("agents.zig").executable(i.config, prog).len == 0) return i.r.fail("tools.{s} is required", .{prog});
}
pub fn status(i: Instance) !Status {
    try validate(i);
    const live = try inspect(i);
    const recorded = if (try i.r.read(try i.state("manager.json"))) |bytes| try i.r.json(?Receipt, bytes) else null;
    const heartbeat = if (try i.r.read(try i.state("heartbeat.json"))) |bytes| try i.r.json(?Heartbeat, bytes) else null;
    const selected = try host.selection(i);
    return .{ .terminal = selected.terminal, .terminal_reason = selected.reason, .manager = live.manager, .recorded_manager = recorded, .heartbeat = heartbeat };
}
pub fn managerPrompt(i: Instance) ![]const u8 {
    const r = i.r;
    if (i.config.operator.name.len == 0 or i.config.log_dir.len == 0 or i.config.tools.br.len == 0) return r.fail("operator.name, log_dir and tools.br are required for startup", .{});
    try @import("detection.zig").validateIntercom(i);
    const exe = try std.process.executablePathAlloc(r.io, r.a);
    const jj = try process.lookPath(r, i.config.tools.jj);
    const has_jj = available: {
        std.Io.Dir.cwd().access(r.io, jj, .{ .execute = true }) catch break :available false;
        break :available true;
    };
    const vcs: []const u8 = if (has_jj) "jj" else "git";
    const jj_info = std.Io.Dir.cwd().statFile(r.io, try r.path(&.{ i.root, ".jj" }), .{}) catch null;
    const home_vcs: []const u8 = if (jj_info != null and jj_info.?.kind == .directory and std.mem.eql(u8, vcs, "jj")) "jj" else "git";
    const history = if (std.mem.eql(u8, vcs, "jj")) "Use jj for local history. Start each task in a fresh change, describe small logical changes with conventional-commit messages, and leave a fresh empty change. Use jj workspace add for sibling workspaces. Existing Git-only repositories use git, conventional commits and a clean worktree instead." else "Use git for local history. Start each task with a clean worktree and commit small logical changes with conventional-commit messages. Leave a clean worktree. Use git worktree add --detach for sibling workspaces; do not create branches unless asked.";
    var values: std.StringHashMap([]const u8) = .init(r.a);
    const command = try std.fmt.allocPrint(r.a, "{s} --home {s}", .{ try template.shellQuote(r, exe), try template.shellQuote(r, i.root) });
    const keys = [_][]const u8{ "HomeVCS", "VCS", "HistoryRules", "Name", "Operator", "Actor", "Instance", "Command", "Br", "State", "Log", "SessionID", "Deputy" };
    const vals = [_][]const u8{ home_vcs, vcs, history, i.config.identity.name, i.config.operator.name, i.config.identity.actor, i.root, command, try template.shellQuote(r, i.config.tools.br), i.config.state_dir, i.config.log_dir, i.config.identity.session_id, i.deputy };
    for (keys, vals) |key, value| try values.put(key, value);
    try values.put("Terminal", host.name(i));
    try values.put("TerminalGuide", host.guide(i));
    try values.put("ManagerProgram", if (i.deputy.len != 0) i.config.agents.deputy.program else i.config.agents.manager.program);
    try values.put("WorkerProgram", i.config.agents.worker.program);
    try values.put("WorkerCommand", try @import("agents.zig").workerCommand(i));
    return template.render(r, @embedFile("assets/manager.md"), values);
}
pub fn start(i: Instance, open_app: bool) !Receipt {
    const r = i.r;
    if (i.deputy.len != 0) return r.fail("Only the main manager may perform this command", .{});
    try validate(i);
    const held = try state.lock(r, try i.state("startup.lock"), true);
    defer held.close(r.io);
    return startLocked(i, open_app);
}
/// A dispatched launch is provably dead when the terminal host no longer has its pane.
/// A `launching` intent has no pane identifier, so it proves nothing.
fn launchGone(terminal: host.Host, previous: Receipt) !bool {
    if (!std.mem.eql(u8, previous.phase, "launched") or previous.session_id.len == 0 or previous.block_id.len == 0) return false;
    if (!previous.terminal.same(terminal.owned)) return false;
    for (try terminal.groups()) |group| {
        const s = try terminal.snapshot(group.session_id);
        for (s.windows) |w| for (w.layers) |layer| for (layer.blocks) |block| {
            if (std.mem.eql(u8, block.block_id, previous.block_id)) return false;
        };
    }
    return true;
}
/// Startup and restart both hold startup.lock before entering the launch path.
pub fn startLocked(i: Instance, open_app: bool) !Receipt {
    const r = i.r;
    const path = try i.state("manager.json");
    const previous: Receipt = if (try r.read(path)) |bytes| try r.json(Receipt, bytes) else .{};
    if (open_app) {
        if (!std.mem.eql(u8, (try host.selection(i)).terminal.backend, "rex")) return r.fail("--open-app is not supported by Herdr; use an existing caller-scoped local server", .{});
        _ = try i.command("/usr/bin/open", &.{ "-g", "-a", i.config.rex.app });
    }
    const endpoint = try host.probe(i, true);
    if (!std.mem.startsWith(u8, endpoint, "unix://")) return r.fail("startup requires a local terminal server", .{});
    const terminal = try host.read(i);
    if (std.mem.eql(u8, terminal.owned.backend, "herdr") and previous.phase.len != 0) try @import("terminal_herdr_launch.zig").checkPending(i);
    const live = try inspect(i);
    if (live.manager) |manager| {
        try state.atomicJSON(r, path, manager);
        return manager;
    }
    const grace = i.config.startup.grace_seconds orelse 300;
    const launching = std.mem.eql(u8, previous.phase, "launching");
    const remaining = grace - (r.now() - previous.started_at);
    if ((launching or std.mem.eql(u8, previous.phase, "launched")) and remaining > 0 and !try launchGone(terminal, previous)) {
        if (launching) return r.fail("a launch intent has no confirmed pane; inspect the terminal before retrying, or run 'jeeves stop' after inspecting to clear the receipt. Startup blocks a duplicate launch for {d:.0} seconds (startup.grace_seconds); {d:.0} seconds remain", .{ grace, @ceil(remaining) });
        return r.fail("recent launch is not visible yet; inspect the terminal before retrying. Startup blocks a duplicate launch for {d:.0} seconds (startup.grace_seconds) unless the recorded pane is confirmed gone; {d:.0} seconds remain", .{ grace, @ceil(remaining) });
    }
    const prompt = try managerPrompt(i);
    var intent: Receipt = .{ .terminal = (try host.selection(i)).terminal, .phase = "launching", .cwd = i.root, .started_at = r.now(), .note = "Launch intent; no terminal creation has been confirmed." };
    try state.atomicJSON(r, path, intent);
    const agents = @import("agents.zig");
    const manager_agent = i.config.agents.manager;
    const is_agy = std.mem.eql(u8, manager_agent.program, "agy");
    const startup_trigger = "You are starting as the manager. Follow the Startup section of your manager instructions now.";
    const agent_argv = if (is_agy) blk: {
        const rules_dir = try agents.writeRules(r, try i.state("agy/manager"), prompt);
        var dirs: std.array_list.Managed([]const u8) = .init(r.a);
        try dirs.appendSlice(&.{ rules_dir, i.config.state_dir });
        if (i.config.log_dir.len != 0) try dirs.append(i.config.log_dir);
        break :blk try agents.argvWithDirs(r, i.config, manager_agent, i.config.identity.name, "", "", "Jeeves automated session v1: manager\n" ++ startup_trigger, dirs.items);
    } else try agents.managerArgv(i, manager_agent, i.config.identity.name, prompt, startup_trigger);
    const payload = try std.mem.concat(r.a, []const u8, &.{ try process.terminalEnv(r), agent_argv });
    var sid = live.sid;
    if (sid.len != 0) {
        const created = try (try host.mutation(i)).launch(.{ .group = sid, .label = i.config.rex.manager_tab, .cwd = i.root, .argv = payload });
        if (created.block_ids.len == 0 or created.window_id.len == 0) return r.fail("terminal host created an ambiguous tab; inspect before retrying", .{});
        intent.block_id = created.block_ids[0];
        intent.window_id = created.window_id;
    } else {
        const created = try (try host.mutation(i)).launch(.{ .group_label = i.config.rex.session_label, .label = i.config.rex.manager_tab, .cwd = i.root, .argv = payload });
        if (created.session_id.len == 0 or created.initial_windows.len == 0 or created.initial_windows[0].block_ids.len == 0) return r.fail("terminal host created an ambiguous session; inspect before retrying", .{});
        sid = created.session_id;
        intent.block_id = created.initial_windows[0].block_ids[0];
        const s = try terminal.snapshot(sid);
        for (s.windows) |w| for (w.layers) |layer| for (layer.blocks) |block| {
            if (std.mem.eql(u8, block.block_id, intent.block_id)) intent.window_id = w.window_id;
        };
        if (intent.window_id.len == 0) return r.fail("created block not visible; inspect before retrying", .{});
    }
    intent.phase = "launched";
    intent.session_id = sid;
    intent.note = "Terminal host confirmed dispatch. Verify manager startup and its watcher heartbeat.";
    try state.atomicJSON(r, path, intent);
    return intent;
}
