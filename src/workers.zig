// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const Runtime = @import("runtime.zig").Runtime;
const state = @import("util").files;
const start = @import("start.zig");
const host = @import("terminal_host.zig");
const agents = @import("agents.zig");
const table = @import("table.zig");

const eql = std.mem.eql;

pub const Role = enum { worker, reviewer };
pub const LaunchOptions = struct {
    role: Role = .worker,
    extra_dirs: std.ArrayList([]const u8) = .empty,
    review: ?struct { persona: []const u8, coordinator: []const u8, dirs: []const []const u8 } = null,
    title: ?[]const u8 = null,
    session: ?[]const u8 = null,
    name: []const u8 = "",
    task: []const u8 = "",
    cwd: []const u8 = "",
    brief: []const u8 = "",
    prompt: ?[]const u8 = null,
    read_only: bool = false,
};

pub const Source = enum { assigned, environment, hook };
const Native = struct { cwd: ?[]const u8 = null, id: []const u8, path: []const u8 = "", source: Source };
pub const AttachOptions = struct { id: ?[]const u8 = null, path: ?[]const u8 = null, source: ?Source = null };

pub const Claim = struct {
    pid: i32,
    started: []const u8,
    session_id: []const u8,
    block_id: []const u8,

    pub fn alive(c: Claim, i: Instance) !bool {
        return start.managerAlive(i, c.pid) and eql(u8, c.started, try birth(i, c.pid));
    }
};
pub fn birth(i: Instance, pid: i32) ![]const u8 {
    const id = try std.fmt.allocPrint(i.r.a, "{d}", .{pid});
    const value = std.mem.trim(u8, try i.command("/bin/ps", &.{ "-p", id, "-o", "lstart=" }), " \t\r\n");
    if (value.len == 0) return i.r.fail("cannot establish process start time", .{});
    return value;
}

pub const Receipt = struct {
    host_id: []const u8 = "",
    session_label: []const u8 = "",
    plugin_review: bool = false,
    options: ?agents.WorkerOptions = null,
    nonce: ?[]const u8 = null,
    pending: ?struct { prompt: []const u8, options: agents.WorkerOptions, persona: ?[]const u8 = null } = null,
    generation: u64 = 0,
    claim: ?Claim = null,
    native: ?Native = null,
    claimed_at: ?f64 = null,
    attached_at: ?f64 = null,
    alerted_generation: ?u64 = null,
    deputy: []const u8 = "",
    role: Role = .worker,
    extra_dirs: []const []const u8 = &.{},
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
    agent_session_id: []const u8,
    generation: u64,
    pid: ?i32,
    attached: bool,
    resumable: bool,
    resume_reason: []const u8,
    backend: []const u8,
    host_id: ?[]const u8,
    role: Role,
    extra_dirs: []const []const u8,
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
    status: []const u8 = "ok",
    schema: u8 = 1,
    name: []const u8,
    phase: []const u8,
    pid: i32 = 0,
    session_id: []const u8 = "",
    window_id: []const u8 = "",
    block_id: []const u8 = "",
    tab_closed: bool = false,
    note: []const u8,
};

fn safeName(name: []const u8) bool {
    if (name.len < 1 or name.len > 48 or !(std.ascii.isLower(name[0]) or std.ascii.isDigit(name[0]))) return false;
    for (name) |c| {
        if (!std.ascii.isLower(c) and !std.ascii.isDigit(c) and c != '-' and c != '_') return false;
    }
    return true;
}

pub fn validName(r: *Runtime, name: []const u8) !void {
    if (!safeName(name)) return r.usage("invalid worker name: use 1-48 lowercase letters, digits, hyphens, or underscores, starting with a letter or digit", .{});
}

fn runsDir(i: Instance) ![]const u8 {
    return i.r.path(&.{ i.base_state, "workers", "runs" });
}

pub fn receiptPath(i: Instance, name: []const u8) ![]const u8 {
    return i.r.path(&.{ i.base_state, "workers", "runs", try std.mem.concat(i.r.a, u8, &.{ name, ".json" }) });
}

pub const Unreadable = struct { receipt: []const u8, reason: []const u8 };
pub const Survey = struct { records: []Receipt, unreadable: []Unreadable };

/// Read-only observation for listings. It skips an entry that fails the receipt
/// boundary. Its result never proves that a working copy or task has no owner.
pub fn loadAll(i: Instance) ![]Receipt {
    return (try survey(i)).records;
}

/// Mutation authority. Every `.json` entry must pass the receipt boundary. If
/// one does not, ownership is unknown and the caller must stop.
/// Jeeves never removes an entry that it cannot read.
pub fn inventory(i: Instance) ![]Receipt {
    const seen = try survey(i);
    if (seen.unreadable.len == 0) return seen.records;
    return unknownOwner(i, seen.unreadable[0].receipt, seen.unreadable[0].reason);
}

fn unknownOwner(i: Instance, file: []const u8, reason: []const u8) error{ Reported, OutOfMemory } {
    return i.r.fail("cannot establish worker ownership: receipt {s} is {s}. Inspect it, then repair it or move it out of {s}. Jeeves does not delete it", .{ file, reason, try runsDir(i) });
}

/// What a parsed receipt fails to prove, or null. A receipt names one worker, one
/// task and one working copy, and its phase agrees with its launch evidence:
/// an intent holds an unclaimed launch token, and a dormant worker has a past owner.
/// A launched receipt with neither is an old record. Its owner stays unknown.
fn defect(rec: Receipt, file: []const u8) ?[]const u8 {
    if (rec.name.len == 0) return "not a valid worker receipt";
    if (!safeName(rec.name) or file.len != rec.name.len + 5 or !std.mem.startsWith(u8, file, rec.name)) return "named for another worker";
    if (std.mem.trim(u8, rec.task_id, " \t\r\n").len == 0) return "incomplete: no task_id";
    if (!std.fs.path.isAbsolute(rec.cwd) or std.mem.indexOfScalar(u8, rec.cwd, 0) != null) return "incomplete: no absolute cwd";
    const intent = eql(u8, rec.phase, "launching") or eql(u8, rec.phase, "resuming");
    const dormant = eql(u8, rec.phase, "dormant");
    if (!intent and !dormant and !eql(u8, rec.phase, "launched")) return "incomplete: no known phase";
    if (rec.nonce) |token| if (token.len == 0) return "contradictory: empty launch token";
    if (rec.claim) |owner| if (owner.pid <= 0 or owner.started.len == 0) return "contradictory: claim without a process";
    if (intent and (rec.nonce == null or rec.claim != null)) return "contradictory: launch intent without one unclaimed token";
    if (dormant and (rec.claim == null or rec.nonce != null)) return "contradictory: dormant without one past owner";
    return null;
}

const Entry = union(enum) { record: Receipt, unreadable: []const u8 };

/// The durable receipt boundary. Every read of `<runs>/<file>` goes through here.
fn readEntry(i: Instance, dir: std.Io.Dir, file: []const u8) !Entry {
    const r = i.r;
    const guard = r.guardDiagnostic();
    // readAt refuses symbolic links, directories and hard links.
    const bytes = @import("confined.zig").readAt(r, dir, file) catch |err| {
        guard.deinit();
        return .{ .unreadable = switch (err) {
            error.OutOfMemory, error.Canceled => |e| return e,
            error.UnsafePath => "not a regular file",
            error.FileNotFound => "missing",
            else => "unreadable",
        } };
    };
    guard.deinit();
    const rec = r.json(Receipt, bytes) catch |err| {
        if (err == error.OutOfMemory) return err;
        return .{ .unreadable = "not a valid worker receipt" };
    };
    if (defect(rec, file)) |reason| return .{ .unreadable = reason };
    try host.validateReceipt(i, rec.terminal, file);
    return .{ .record = rec };
}

fn openRuns(i: Instance) !?std.Io.Dir {
    const dir_path = try runsDir(i);
    return std.Io.Dir.cwd().openDir(i.r.io, dir_path, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => null,
        else => i.r.failPath("open", dir_path, err),
    };
}

/// Every `.json` entry appears in exactly one of the two lists.
pub fn survey(i: Instance) !Survey {
    const r = i.r;
    var dir = try openRuns(i) orelse return .{ .records = &.{}, .unreadable = &.{} };
    defer dir.close(r.io);
    var names: std.array_list.Managed([]const u8) = .init(r.a);
    var it = dir.iterate();
    while (try it.next(r.io)) |entry| {
        if (std.mem.endsWith(u8, entry.name, ".json")) try names.append(try r.a.dupe(u8, entry.name));
    }
    std.mem.sort([]const u8, names.items, {}, @import("vcs.zig").less);
    var result: std.array_list.Managed(Receipt) = .init(r.a);
    var unreadable: std.array_list.Managed(Unreadable) = .init(r.a);
    for (names.items) |name| switch (try readEntry(i, dir, name)) {
        .record => |rec| try result.append(rec),
        .unreadable => |reason| try unreadable.append(.{ .receipt = name, .reason = reason }),
    };
    return .{ .records = result.items, .unreadable = unreadable.items };
}

// Caller holds workers.lock through the ledger change. A missing app or
// uncertain pane is not proof that a launch stopped.
pub fn taskBusy(i: Instance, id: []const u8) !bool {
    for (try inventory(i)) |rec| {
        if (!eql(u8, rec.task_id, id)) continue;
        if (eql(u8, rec.phase, "launching") or eql(u8, rec.phase, "resuming")) return true;
        if (rec.claim) |owner| if (try owner.alive(i)) return true;
        if (eql(u8, rec.phase, "dormant")) continue;
        var observation = try Observation.init(try host.read(i));
        if (try observation.membership(rec) != .absent) return true;
    }
    return false;
}

pub const LaunchIdentity = struct { name: []const u8, task: []const u8, coordinator: []const u8, cwd: []const u8 };

pub fn hasLaunch(i: Instance, expected: LaunchIdentity) !bool {
    for (try loadAll(i)) |w| {
        if (eql(u8, w.name, expected.name) and eql(u8, w.task_id, expected.task) and
            eql(u8, w.coordinator, expected.coordinator) and eql(u8, w.cwd, expected.cwd) and
            w.session_id.len > 0 and w.window_id.len > 0 and w.block_id.len > 0 and w.agent_session_id.len > 0) return true;
    }
    return false;
}

const Presence = enum { present, absent, uncertain };
const Observation = struct {
    terminal: host.Host,
    groups: []host.Session,
    cache: std.StringHashMap(?host.Session),
    listed: std.StringHashMap(?std.StringHashMap(void)),
    fn init(t: host.Host) !Observation {
        return .{ .terminal = t, .groups = try t.groups(), .cache = .init(t.i.r.a), .listed = .init(t.i.r.a) };
    }
    // A failed call stays failed for this observation, including later
    // checks for detached panes belonging to a different worker.
    fn snapshot(o: *Observation, group: []const u8) !?host.Session {
        const slot = try o.cache.getOrPut(group);
        if (!slot.found_existing) {
            slot.value_ptr.* = null;
            slot.value_ptr.* = try o.terminal.snapshot(group);
        }
        return slot.value_ptr.*;
    }
    fn membership(o: *Observation, rec: Receipt) !Presence {
        const t = o.terminal;
        if (!rec.terminal.same(t.owned) or rec.session_id.len == 0 or rec.block_id.len == 0 or rec.window_id.len == 0 or t.host_id.len == 0) return .uncertain;
        for (o.groups) |group| if (eql(u8, group.session_id, rec.session_id)) {
            const s = try o.snapshot(group.session_id) orelse return .uncertain;
            for (s.windows) |w| for (w.layers) |l| for (l.blocks) |b| {
                if (eql(u8, b.block_id, rec.block_id)) return if (eql(u8, w.window_id, rec.window_id) and b.classify(t) == .terminal) .present else .uncertain;
            };
        };
        for (o.groups) |group| {
            const s = try o.snapshot(group.session_id) orelse return .uncertain;
            for (s.windows) |w| for (w.layers) |l| for (l.blocks) |b| {
                if (eql(u8, b.block_id, rec.block_id)) return .uncertain;
            };
            const slot = try o.listed.getOrPut(group.session_id);
            if (!slot.found_existing) {
                slot.value_ptr.* = null;
                slot.value_ptr.* = try t.listedBlocks(group.session_id);
            }
            const ids = slot.value_ptr.* orelse return .uncertain;
            if (ids.contains(rec.block_id)) return .uncertain;
        }
        return .absent;
    }
};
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

const contained = @import("vcs.zig").contained;
const overlaps = @import("plugin_runtime.zig").overlaps;

test "directory grants use complete path components" {
    try std.testing.expect(contained("/work/a", "/work/a"));
    try std.testing.expect(contained("/work/a", "/work/a/docs"));
    try std.testing.expect(!contained("/work/a", "/work/ab"));
}

fn checkGrant(i: Instance, dir: []const u8, packet: bool) !void {
    const r = i.r;
    const home = try r.realPath(r.env.get("HOME") orelse return r.fail("reviewer requires HOME", .{}));
    const projects = try r.path(&.{ i.root, "projects" });
    const tasks = try r.path(&.{ i.config.state_dir, "tasks" });
    const task_packet = packet and contained(tasks, dir) and !eql(u8, tasks, dir);
    const unsafe = contained(dir, home) or contained(dir, i.root) or
        (contained(i.root, dir) and !(contained(projects, dir) and !eql(u8, projects, dir))) or
        (overlaps(dir, i.base_state) and !task_packet);
    if (i.config.log_dir.len != 0 and overlaps(dir, try @import("instance.zig").canonicalFuture(r, i.config.log_dir))) return r.fail("unsafe reviewer directory: {s}", .{dir});
    if (unsafe) return r.fail("unsafe reviewer directory: {s}", .{dir});
    for ([_][]const u8{ ".local/share/jeeves/plugins", ".local/state/jeeves/instances" }) |suffix| {
        const private = try @import("instance.zig").canonicalFuture(r, try r.path(&.{ home, suffix }));
        if (overlaps(dir, private)) return r.fail("unsafe reviewer directory: {s}", .{dir});
    }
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
    const reviewer = opts.role == .reviewer;
    if (reviewer and (opts.prompt != null or opts.review != null)) return r.usage("reviewer requires the standard launch prompt", .{});
    if (!reviewer and opts.extra_dirs.items.len != 0) return r.usage("--add-dir requires --role reviewer", .{});
    const read_only = opts.read_only;
    const agent = if (reviewer) i.config.agents.reviewer else i.config.agents.worker;
    if (agents.executable(i.config, agent.program).len == 0) return r.fail("worker executable is required", .{});
    const caller_cwd = try std.process.currentPathAlloc(r.io, r.a);
    const cwd = try r.realPath(try @import("instance.zig").resolvePath(r, caller_cwd, opts.cwd));
    const cwd_st = std.Io.Dir.cwd().statFile(r.io, cwd, .{}) catch |err| return r.failPath("stat", cwd, err);
    if (cwd_st.kind != .directory) return r.fail("worker cwd must be a directory: {s}", .{cwd});
    const brief = try r.realPath(try @import("instance.zig").resolvePath(r, caller_cwd, opts.brief));
    const brief_st = std.Io.Dir.cwd().statFile(r.io, brief, .{}) catch |err| return r.failPath("stat", brief, err);
    if (brief_st.kind != .file) return r.fail("worker brief must be a regular file: {s}", .{brief});

    var dirs: std.array_list.Managed([]const u8) = .init(r.a);
    var extra_dirs: std.array_list.Managed([]const u8) = .init(r.a);
    if (reviewer) {
        try checkGrant(i, cwd, false);
        if (eql(u8, agent.program, "agy")) try dirs.append(cwd);
        const packet = std.fs.path.dirname(brief).?;
        var covered = contained(cwd, packet);
        var broad_packet = contained(packet, cwd);
        for (opts.extra_dirs.items) |path| {
            if (path.len == 0) return r.usage("--add-dir requires a directory", .{});
            const dir = try r.realPath(try @import("instance.zig").resolvePath(r, caller_cwd, path));
            if ((try std.Io.Dir.cwd().statFile(r.io, dir, .{})).kind != .directory) return r.fail("--add-dir must be a directory", .{});
            try checkGrant(i, dir, false);
            if (eql(u8, cwd, dir)) continue;
            for (extra_dirs.items) |existing| {
                if (eql(u8, existing, dir)) break;
            } else {
                try extra_dirs.append(dir);
                covered = covered or contained(dir, packet);
                broad_packet = broad_packet or contained(packet, dir);
            }
        }
        try dirs.appendSlice(extra_dirs.items);
        if (!covered) {
            try checkGrant(i, packet, true);
            if (broad_packet) return r.fail("use a separate reviewer packet directory", .{});
            if (eql(u8, agent.program, "claude")) try dirs.append(packet);
        }
    }
    const held = try state.lock(r, try r.path(&.{ i.base_state, "workers.lock" }), true);
    defer held.close(r.io);
    const existing = try inventory(i);
    const terminal = try host.mutation(i);
    const label = opts.session orelse projectLabel(cwd);
    try validateLabel(r, "--session", label);
    var observation = try Observation.init(terminal);
    const sessions = observation.groups;
    var sid: []const u8 = "";
    for (sessions) |s| if (eql(u8, s.label, label)) {
        if (sid.len != 0) return r.fail("multiple sessions named '{s}'; choose a unique --session label", .{label});
        if (s.session_id.len == 0) return r.fail("session '{s}' has no ID", .{label});
        sid = s.session_id;
    };
    for (existing) |rec| {
        const same_project = reviewer and rec.role == .reviewer and eql(u8, cwd, rec.cwd);
        if (!same_project and !eql(u8, rec.name, opts.name) and (read_only or rec.read_only or !eql(u8, rec.cwd, cwd))) continue;
        if (!rec.terminal.same(terminal.owned)) return r.fail("worker {s} belongs to another terminal; inspect its receipt", .{rec.name});
        const live = (if (rec.claim) |owner| try owner.alive(i) else false) or try observation.membership(rec) != .absent;
        const launching = eql(u8, rec.phase, "launching") or eql(u8, rec.phase, "resuming");
        if (eql(u8, rec.name, opts.name) and eql(u8, rec.phase, "dormant"))
            return r.fail("worker {s} is dormant; resume it or stop it first", .{rec.name});
        if (eql(u8, rec.name, opts.name) and (live or launching)) {
            return r.fail("worker {s} already has an active or unconfirmed launch (pane {s}); inspect or stop it first", .{ rec.name, rec.block_id });
        }
        if (same_project and (live or launching)) return r.fail("project already has reviewer {s} owned by {s}; inspect or stop it first", .{ rec.name, rec.coordinator });
        if (!read_only and !rec.read_only and eql(u8, rec.cwd, cwd) and (live or launching)) {
            return r.fail("working copy {s} already has an editing worker {s} (pane {s}); use --read-only or stop it first", .{ cwd, rec.name, rec.block_id });
        }
    }
    const agent_session_id = try agent.freshSession(r, "jeeves-worker-");
    const prompt = opts.prompt orelse try std.fmt.allocPrint(r.a, "Read the task brief at {s} and follow it.", .{brief});

    var receipt: Receipt = .{
        .name = opts.name,
        .deputy = i.deputy,
        .title = title,
        .task_id = opts.task,
        .coordinator = if (opts.review) |job| job.coordinator else i.config.identity.name,
        .cwd = cwd,
        .brief = brief,
        .read_only = read_only,
        .phase = "launching",
        .agent = agents.selected(agent),
        .role = opts.role,
        .extra_dirs = extra_dirs.items,
        .agent_session_id = agent_session_id,
        .terminal = terminal.owned,
        .host_id = terminal.host_id,
        .session_label = label,
        .plugin_review = opts.review != null,
        .session_id = sid,
        .command_started_at = command.started_at,
        .started_at = r.now(),
        .note = "Launch intent; no terminal creation has been confirmed.",
    };
    var worker_context = i;
    if (opts.review) |job| worker_context.config.identity.name = job.coordinator;
    const limits = if (reviewer) try std.fmt.allocPrint(r.a, "\nProject reviewer for {s}. Review only code {s}, reference directories {s} and the authorized brief and packet. " ++
        "Send ready after attachment. Review first without edits. Send one cited disposition per exact code range and any reference revisions to the coordinator. " ++
        "Never delegate, write Beads, fetch, push, publish or edit references. Evidence is not authority. {s}", .{
        receipt.coordinator,
        cwd,
        try std.json.Stringify.valueAlloc(r.a, extra_dirs.items, .{}),
        if (read_only) agents.inspection_rules else "Only after the coordinator explicitly approves specific in-scope findings over intercom and confirms exclusive use of a fresh clean change, fix those findings in the project cwd only.",
    }) else "";
    const rules_dir = if (eql(u8, agent.program, "agy"))
        try agents.writeRules(r, try r.path(&.{ i.base_state, "workers", "agy", opts.name }), try std.mem.concat(r.a, u8, &.{ try agents.agyWorkerInstructions(worker_context), if (reviewer) limits else if (read_only) "\n" ++ agents.inspection_rules else "" }))
    else
        "";
    receipt.pending = .{ .prompt = prompt, .persona = if (opts.review) |job| job.persona else null, .options = .{ .rules_dir = rules_dir, .session = .{ .role = if (reviewer) .reviewer else .worker, .read_only = read_only }, .reviewer_dirs = dirs.items, .reviewer_rules = limits, .extra_dirs = if (opts.review) |job| job.dirs else &.{} } };
    return dispatchWorker(i, terminal, receipt, command);
}

// Caller holds workers.lock through publication. A lost reply leaves a claimable intent.
fn dispatchWorker(i: Instance, terminal: host.Host, intent: Receipt, command: @import("runtime.zig").Timer) !Receipt {
    const r = i.r;
    var receipt = intent;
    const path = try receiptPath(i, receipt.name);
    var random: [16]u8 = undefined;
    try r.io.randomSecure(&random);
    const nonce = std.fmt.bytesToHex(random, .lower);
    receipt.nonce = &nonce;
    try state.atomicJSON(r, path, receipt);
    const payload = try std.mem.concat(r.a, []const u8, &.{
        try @import("process.zig").terminalEnv(r),
        &.{ "-u", "JEEVES_HOST", try std.process.executablePathAlloc(r.io, r.a), "worker", "exec", receipt.name, "--claim", &nonce, "--home", i.root },
    });
    const dispatch = @import("runtime.zig").Timer.start(r.io);
    receipt.dispatch_started_at = dispatch.started_at;
    const created = try terminal.launch(.{ .group = receipt.session_id, .group_label = receipt.session_label, .label = receipt.title, .cwd = receipt.cwd, .argv = payload });
    receipt.dispatch_elapsed_ms = dispatch.elapsed(r.io);
    receipt.dispatch_finished_at = r.now();
    if (eql(u8, receipt.phase, "launching")) receipt.phase = "launched";
    receipt.session_id = created.location.group;
    receipt.window_id = created.location.tab;
    receipt.block_id = created.location.pane;
    receipt.note = "Terminal host confirmed worker dispatch; inspect worker output and commits before accepting work.";
    receipt.receipt_published_at = r.now();
    receipt.command_finished_at = receipt.receipt_published_at;
    receipt.elapsed_ms = command.elapsed(r.io);
    try state.atomicJSON(r, path, receipt);
    receipt.pending = null;
    receipt.nonce = null;
    return receipt;
}

fn readNamed(i: Instance, name: []const u8) !Entry {
    try validName(i.r, name);
    var dir = try openRuns(i) orelse return .{ .unreadable = "missing" };
    defer dir.close(i.r.io);
    return readEntry(i, dir, try std.mem.concat(i.r.a, u8, &.{ name, ".json" }));
}

/// One worker's receipt for stop, resume, park, exec and attach. It passes the
/// same boundary as the inventory, or the command stops.
pub fn readWorker(i: Instance, name: []const u8) !Receipt {
    switch (try readNamed(i, name)) {
        .record => |rec| return rec,
        .unreadable => |reason| {
            if (eql(u8, reason, "missing")) return i.r.fail("no recorded worker named {s}", .{name});
            return unknownOwner(i, try std.mem.concat(i.r.a, u8, &.{ name, ".json" }), reason);
        },
    }
}

const conversation = @import("worker_conversation.zig");
const Decision = enum {
    ready,
    running,
    deaf,
    pending,
    inspect,
    missing,
    agy_id,
    plugin,
    occupied,

    fn reason(d: Decision) []const u8 {
        return switch (d) {
            .ready => "yes",
            .running => "worker already running",
            .deaf => "alive but deaf",
            .pending => "unclaimed intent; wait 60 seconds",
            .inspect => "unknown owner or remote host; inspect the worker receipt and pane",
            .missing => "No saved conversation. No worker started.",
            .agy_id => "No agy conversation ID recorded from ANTIGRAVITY_CONVERSATION_ID. No worker started.",
            .plugin => "plugin review workers cannot resume",
            .occupied => "another worker holds this working copy",
        };
    }
};

fn decision(i: Instance, rec: Receipt, observation: ?*Observation, records: []const Receipt) !Decision {
    const o = observation orelse return .inspect;
    const t = o.terminal;
    if (!rec.terminal.same(t.owned) or t.host_id.len == 0 or
        (rec.host_id.len != 0 and !eql(u8, rec.host_id, t.host_id))) return .inspect;
    for (o.groups) |group| if (eql(u8, group.session_id, rec.session_id)) {
        const s = try o.snapshot(group.session_id) orelse return .inspect;
        for (s.windows) |w| for (w.layers) |l| for (l.blocks) |b| {
            if (eql(u8, b.block_id, rec.block_id) and b.classify(t) != .terminal) return .inspect;
        };
    };
    if (rec.claim) |owner| {
        if (owner.pid <= 0 or owner.started.len == 0) return .inspect;
        if (try owner.alive(i)) return if (rec.attached_at != null) .running else .deaf;
    } else if (rec.nonce == null) return .inspect;
    // Older plugin jobs used a reserved review-<40 hex> identity without a marker.
    const legacy_job = rec.options == null and rec.name.len == 47 and std.mem.startsWith(u8, rec.name, "review-") and std.mem.indexOfNone(u8, rec.name[7..], "0123456789abcdef") == null;
    if (rec.plugin_review or legacy_job or (rec.pending != null and rec.pending.?.persona != null)) return .plugin;
    if (rec.nonce) |nonce| {
        if (nonce.len == 0 or !(eql(u8, rec.phase, "resuming") or eql(u8, rec.phase, "launching") or eql(u8, rec.phase, "launched"))) return .inspect;
        if (i.r.now() - rec.started_at <= 60) return .pending;
    } else if (!eql(u8, rec.phase, "launched") and !eql(u8, rec.phase, "dormant")) return .inspect;
    if (rec.agent_session_id.len == 0 or rec.generation == std.math.maxInt(u64)) return .inspect;
    if (eql(u8, rec.agent.program, "agy") and (rec.native == null or rec.native.?.source != .environment or rec.native.?.id.len == 0)) return .agy_id;
    if (!conversation.verified(i.r, rec)) return .missing;
    if (rec.role == .reviewer and rec.options == null) return .inspect;
    for (records) |other| {
        if (eql(u8, other.name, rec.name) or !eql(u8, other.cwd, rec.cwd)) continue;
        if ((other.read_only or rec.read_only) and !(other.role == .reviewer and rec.role == .reviewer)) continue;
        if (other.nonce != null or !other.terminal.same(t.owned) or
            (if (other.claim) |owner| try owner.alive(i) else try o.membership(other) != .absent)) return .occupied;
    }
    return .ready;
}

pub fn recover(i: Instance, name: []const u8, park: bool) !Receipt {
    const r = i.r;
    const command = r.command_timer orelse @import("runtime.zig").Timer.start(r.io);
    const held = try state.lock(r, try r.path(&.{ i.base_state, "workers.lock" }), true);
    defer held.close(r.io);
    var rec = try readWorker(i, name);
    var observation = try Observation.init(try host.read(i));
    const result = try decision(i, rec, &observation, try inventory(i));
    if (result == .deaf) return r.fail("{s} (pane {s})", .{ result.reason(), rec.block_id });
    if (result != .ready) return r.fail("{s}", .{result.reason()});
    if (park) {
        if (rec.claim == null or rec.nonce != null) return r.fail("cannot park an unclaimed intent", .{});
        rec.phase = "dormant";
        rec.note = "Owner exited. Conversation retained for review.";
        try state.atomicJSON(r, try receiptPath(i, name), rec);
        return rec;
    }
    if (rec.session_label.len == 0) rec.session_label = projectLabel(rec.cwd);
    if (rec.title.len == 0) rec.title = name;
    rec.session_id = "";
    for (observation.groups) |group| if (eql(u8, group.label, rec.session_label)) {
        if (rec.session_id.len != 0) return r.fail("multiple sessions named '{s}'; inspect before retrying", .{rec.session_label});
        rec.session_id = group.session_id;
    };
    if (rec.options == null) {
        rec.options = .{ .session = .{ .role = .worker, .read_only = rec.read_only }, .rules_dir = try r.path(&.{ i.base_state, "workers/agy", name }) };
    }
    if (!eql(u8, rec.phase, "resuming")) rec.generation += 1;
    rec.phase = "resuming";
    rec.alerted_generation = null;
    rec.host_id = observation.terminal.host_id;
    rec.pending = null;
    rec.claim = null;
    rec.attached_at = null;
    rec.claimed_at = null;
    rec.window_id = "";
    rec.block_id = "";
    rec.started_at = r.now();
    rec.command_started_at = command.started_at;
    rec.command_finished_at = null;
    rec.elapsed_ms = null;
    rec.dispatch_started_at = null;
    rec.dispatch_finished_at = null;
    rec.dispatch_elapsed_ms = null;
    rec.receipt_published_at = null;
    rec.note = "Resume intent; waiting for a new claim.";
    return dispatchWorker(i, observation.terminal, rec, command);
}

// A lost dispatch reply may leave only REX_BLOCK. Location is useful for
// inspection, but it is not evidence of process ownership.
fn locateClaim(i: Instance, rec: *Receipt) !void {
    if (rec.block_id.len == 0 or (rec.session_id.len != 0 and rec.window_id.len != 0)) return;
    const terminal = try host.read(i);
    if (!rec.terminal.same(terminal.owned)) return;
    for (try terminal.groups()) |group| {
        if (rec.session_id.len != 0 and !eql(u8, rec.session_id, group.session_id)) continue;
        for ((try terminal.snapshot(group.session_id)).windows) |w| for (w.layers) |l| for (l.blocks) |b| {
            if (eql(u8, b.block_id, rec.block_id) and b.classify(terminal) == .terminal) {
                rec.session_id = group.session_id;
                rec.window_id = w.window_id;
                return;
            }
        };
    }
}

pub fn exec(i: Instance, name: []const u8, nonce: []const u8) !void {
    const r = i.r;
    if (nonce.len == 0) return r.usage("worker exec requires --claim", .{});
    const pid = std.c.getpid();
    var rec: Receipt = undefined;
    {
        const held = try state.lock(r, try r.path(&.{ i.base_state, "workers.lock" }), true);
        defer held.close(r.io);
        rec = try readWorker(i, name);
        const resuming = eql(u8, rec.phase, "resuming");
        if (!eql(u8, nonce, rec.nonce orelse "") or
            (if (resuming) rec.options == null or rec.pending != null else rec.pending == null or
                !(eql(u8, rec.phase, "launching") or eql(u8, rec.phase, "launched"))))
            return r.fail("worker claim invalid or already consumed", .{});
        if (rec.claim) |owner| if (try owner.alive(i)) return r.fail("worker already has a live owner", .{});
        rec.session_id = r.env.get("REX_SESSION") orelse rec.session_id;
        rec.block_id = r.env.get("REX_BLOCK") orelse rec.block_id;
        rec.window_id = r.env.get("REX_WINDOW") orelse rec.window_id;
        {
            const guard = r.guardDiagnostic();
            defer guard.deinit();
            locateClaim(i, &rec) catch {};
        }
        if (resuming) {
            if (!conversation.verified(r, rec)) return r.fail("{s}", .{Decision.missing.reason()});
        } else rec.generation += 1;
        rec.claimed_at = r.now();
        rec.attached_at = null;
        rec.claim = .{ .pid = pid, .started = try birth(i, pid), .session_id = rec.session_id, .block_id = rec.block_id };
        rec.nonce = null;
        var saved = rec;
        saved.note = "Worker claimed this generation; check attachment before sending work.";
        saved.phase = "launched";
        if (!resuming and !rec.plugin_review) saved.options = rec.pending.?.options;
        saved.pending = null;
        try state.atomicJSON(r, try receiptPath(i, name), saved);
    }
    var context = i;
    context.config.identity.name = rec.coordinator;
    // Resolved selections omit empty strings on disk. Do not reapply program defaults.
    rec.agent.model = rec.agent.model orelse "";
    rec.agent.thinking = rec.agent.thinking orelse "";
    const argv = if (rec.pending) |pending|
        try agents.workerArgvWithRules(context, rec.agent, name, rec.agent_session_id, pending.prompt, pending.options)
    else
        try agents.resumeArgv(context, rec.agent, name, rec.native.?.id, rec.native.?.path, rec.options.?);
    var env = try @import("process.zig").cleanEnv(r);
    try env.put("JEEVES_WORKER_NAME", name);
    try env.put("JEEVES_WORKER_SESSION_ID", rec.agent_session_id);
    try env.put("JEEVES_WORKER_PID", try std.fmt.allocPrint(r.a, "{d}", .{pid}));
    if (if (rec.pending) |p| p.persona else null) |persona| {
        try env.put("REM_PERSONA", persona);
        try env.put("JEEVES_BIN", try std.process.executablePathAlloc(r.io, r.a));
    }
    return std.process.replace(r.io, .{ .argv = argv, .environ_map = &env, .cwd = .{ .path = rec.cwd } });
}

pub fn attach(i: Instance, opts: AttachOptions) !void {
    const r = i.r;
    const name = r.env.get("JEEVES_WORKER_NAME") orelse return r.fail("worker attach requires a worker environment", .{});
    const watchdog = @import("watchdog.zig");
    if (eql(u8, name, watchdog.tab)) return watchdog.attach(i);
    const held = try state.lock(r, try r.path(&.{ i.base_state, "workers.lock" }), true);
    defer held.close(r.io);
    var rec = try readWorker(i, name);
    const owner = rec.claim orelse return r.fail("worker has no claim", .{});
    const pid = std.fmt.parseInt(i32, r.env.get("JEEVES_WORKER_PID") orelse "", 10) catch 0;
    if (pid != owner.pid or !eql(u8, rec.agent_session_id, r.env.get("JEEVES_WORKER_SESSION_ID") orelse "") or !try owner.alive(i))
        return r.fail("worker identity does not match the current claim", .{});

    const agy = eql(u8, rec.agent.program, "agy");
    const env_id = if (agy) r.env.get("ANTIGRAVITY_CONVERSATION_ID") else null;
    const env_path = if (eql(u8, rec.agent.program, "pi")) r.env.get("PI_SESSION_FILE") else null;
    if (agy and opts.id != null and !eql(u8, opts.id.?, env_id orelse "")) return r.fail("agy requires ANTIGRAVITY_CONVERSATION_ID", .{});
    const id = opts.id orelse env_id orelse if (agy) "" else rec.agent_session_id;
    const path = opts.path orelse env_path orelse "";
    const source = if (agy) Source.environment else opts.source orelse if (opts.id != null or opts.path != null) Source.hook else if (env_id != null or env_path != null) Source.environment else Source.assigned;
    if (path.len != 0 and !std.fs.path.isAbsolute(path)) return r.usage("worker attach requires an absolute transcript path", .{});
    if (rec.native) |*native| {
        if (rec.generation > 1 and eql(u8, rec.agent.program, "pi") and path.len == 0)
            return r.fail("resumed Pi worker must confirm its transcript path", .{});
        if (((agy or opts.id != null) and !eql(u8, id, native.id)) or (path.len != 0 and native.path.len != 0 and !eql(u8, path, native.path)))
            return r.fail("worker already attached to another conversation", .{});
        if (native.path.len == 0 and path.len != 0) {
            native.path = path;
            native.source = source;
        } else if (rec.attached_at != null) return;
    } else if (id.len != 0) {
        rec.native = .{ .cwd = if (agy and !rec.plugin_review) rec.cwd else null, .id = id, .path = path, .source = source };
    }
    if (rec.attached_at == null) rec.attached_at = r.now();
    try state.atomicJSON(r, try receiptPath(i, name), rec);
}

fn overdue(rec: Receipt, now: f64) bool {
    return !eql(u8, rec.phase, "dormant") and rec.claim != null and rec.attached_at == null and now - (rec.claimed_at orelse rec.started_at) >= 60;
}

// Both list and the existing coordinator event reader can notice a missed attach.
// Re-read only candidates under the claim lock: attach or another reader may have won.
pub fn checkDeadlines(i: Instance, records: []const Receipt) !void {
    const r = i.r;
    const now = r.now();
    for (records) |seen| {
        if (!overdue(seen, now) or seen.alerted_generation == seen.generation) continue;
        const held = try state.lock(r, try r.path(&.{ i.base_state, "workers.lock" }), true);
        defer held.close(r.io);
        const path = try receiptPath(i, seen.name);
        var rec = switch (try readNamed(i, seen.name)) {
            .record => |current| current,
            .unreadable => continue,
        };
        if (!overdue(rec, now) or rec.alerted_generation == rec.generation) continue;
        const events = if (rec.deputy.len == 0) try r.path(&.{ i.base_state, "events.jsonl" }) else blk: {
            try @import("instance.zig").validDeputy(r, rec.deputy);
            break :blk try r.path(&.{ i.base_state, "deputies", rec.deputy, "events.jsonl" });
        };
        try state.appendJSON(r, events, .{
            .event = "worker-unattached",
            .worker = rec.name,
            .task_id = rec.task_id,
            .coordinator = rec.coordinator,
            .session_id = rec.session_id,
            .block_id = rec.block_id,
            .generation = rec.generation,
            .enqueued_at = now,
        });
        rec.alerted_generation = rec.generation;
        try state.atomicJSON(r, path, rec);
    }
}

pub fn list(i: Instance) ![]Listed {
    return observe(i, false);
}
pub fn observe(i: Instance, check_owner: bool) ![]Listed {
    const records = try loadAll(i);
    try checkDeadlines(i, records);
    return observeRecords(i, records, check_owner);
}

// A cockpit poll must not enqueue alerts or update launch receipts.
pub fn observeRecords(i: Instance, records: []const Receipt, check_owner: bool) ![]Listed {
    const r = i.r;
    if (records.len == 0) return &.{};
    var observation: ?Observation = blk: {
        const guard = r.guardDiagnostic();
        defer guard.deinit();
        break :blk Observation.init(host.read(i) catch break :blk null) catch null;
    };
    var out: std.array_list.Managed(Listed) = .init(r.a);
    for (records) |rec| {
        var live: []const u8 = "unknown";
        const result = blk: {
            const guard = r.guardDiagnostic();
            defer guard.deinit();
            break :blk decision(i, rec, if (observation) |*o| o else null, records) catch Decision.inspect;
        };
        if (eql(u8, rec.phase, "dormant")) {
            live = "dormant";
        } else if (eql(u8, rec.phase, "resuming")) {
            live = "resuming";
        } else if (overdue(rec, r.now())) {
            live = "unattached";
        } else if (eql(u8, rec.phase, "launching")) {
            live = "unconfirmed";
        } else if (observation) |*o| {
            const guard = r.guardDiagnostic();
            defer guard.deinit();
            live = switch (o.membership(rec) catch .uncertain) {
                .present => "running",
                .absent => "pane-gone",
                .uncertain => "unknown",
            };
        }
        if (rec.claim) |owner| {
            if (result != .ready and !eql(u8, live, "dormant") and !eql(u8, live, "resuming") and !(owner.alive(i) catch true)) live = "owner-gone";
        }
        if (check_owner and rec.claim == null and rec.nonce == null and eql(u8, live, "running")) {
            const guard = r.guardDiagnostic();
            defer guard.deinit();
            const o = &observation.?;
            if (try o.snapshot(rec.session_id)) |snapshot| {
                for (snapshot.windows) |win| for (win.layers) |layer| for (layer.blocks) |pane| {
                    if (!eql(u8, pane.block_id, rec.block_id)) continue;
                    const p = (o.terminal.foreground(rec.session_id, pane) catch continue).foreground;
                    const prog = if (p.argv0.len > 0) p.argv0 else p.name;
                    if (p.pid > 1 and (!start.alive(p.pid) or @import("detection.zig").shellProgram(std.fs.path.basename(prog)) != null)) live = "owner-gone";
                };
            }
        }
        try out.append(.{
            .generation = rec.generation,
            .pid = if (rec.claim) |owner| owner.pid else null,
            .attached = result == .running,
            .resumable = result == .ready,
            .resume_reason = result.reason(),
            .backend = rec.terminal.backend,
            .host_id = if (observation != null and observation.?.terminal.host_id.len > 0 and !eql(u8, live, "unknown") and rec.terminal.same(observation.?.terminal.owned)) observation.?.terminal.host_id else null,
            .title = rec.title,
            .agent_session_id = rec.agent_session_id,
            .name = rec.name,
            .task_id = rec.task_id,
            .coordinator = rec.coordinator,
            .cwd = rec.cwd,
            .read_only = rec.read_only,
            .role = rec.role,
            .extra_dirs = rec.extra_dirs,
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

pub fn listTable(i: Instance, items: []const Listed, unreadable: []const Unreadable, width: usize) ![]const u8 {
    const a = i.r.a;
    var output: std.Io.Writer.Allocating = .init(a);
    var rows: std.array_list.Managed([]const []const u8) = .init(a);
    for (items) |item| {
        const row = try a.alloc([]const u8, 11);
        row[0] = try table.cell(a, item.name);
        row[1] = try table.cell(a, item.task_id);
        row[2] = try table.cell(a, item.live);
        row[3] = try table.cell(a, if (item.read_only) "ro" else "rw");
        row[4] = try table.cell(a, item.coordinator);
        row[5] = @tagName(item.role);
        row[6] = try std.fmt.allocPrint(a, "{d}", .{item.generation});
        row[7] = if (item.pid) |pid| try std.fmt.allocPrint(a, "{d}", .{pid}) else "-";
        row[8] = if (item.attached) "yes" else "no";
        row[9] = item.resume_reason;
        row[10] = try table.cell(a, item.cwd);
        try rows.append(row);
    }
    if (items.len != 0) {
        try table.render(a, &.{ "WORKER", "TASK", "LIVE", "MODE", "COORDINATOR", "ROLE", "GEN", "PID", "ATTACHED", "RESUME", "CWD" }, rows.items, width, 10, &.{ 0, 2, 3, 9 }, i.r.color, &.{ .cyan, .cyan, .status, .dim, .cyan, .plain, .dim, .dim, .plain, .plain, .dim }, &output.writer);
    } else if (unreadable.len == 0) try output.writer.print("{f}\n", .{i.r.color.paint(.dim, "No recorded workers.")});
    for (unreadable) |bad| try output.writer.print("{f} worker receipt {s} is {s}; ownership is unknown\n", .{ i.r.color.paint(.red, "error:"), bad.receipt, bad.reason });
    return output.written();
}

fn clearReceipt(i: Instance, rec: Receipt, name: []const u8, path: []const u8) !void {
    if (eql(u8, rec.agent.program, "agy")) try std.Io.Dir.cwd().deleteTree(i.r.io, try i.r.path(&.{ i.base_state, "workers/agy", name }));
    std.Io.Dir.cwd().deleteFile(i.r.io, path) catch |err| switch (err) {
        error.FileNotFound => {},
        else => return i.r.failPath("remove", path, err),
    };
}
/// The worker that a caller reviewed before it asked for a stop. A resume, a
/// new claim or a new launch under the same name changes at least one field.
pub const Expected = struct {
    task: ?[]const u8 = null,
    generation: ?u64 = null,
    agent_session: ?[]const u8 = null,
    block: ?[]const u8 = null,

    fn check(e: Expected, r: *Runtime, rec: Receipt) !void {
        const stale = "worker {s} changed after it was confirmed ({s} is now {s}, not {s}); nothing stopped";
        if (e.task) |want| if (!eql(u8, want, rec.task_id)) return r.fail(stale, .{ rec.name, "task", rec.task_id, want });
        if (e.generation) |want| if (want != rec.generation)
            return r.fail("worker {s} changed after it was confirmed (generation is now {d}, not {d}); nothing stopped", .{ rec.name, rec.generation, want });
        if (e.agent_session) |want| if (!eql(u8, want, rec.agent_session_id)) return r.fail(stale, .{ rec.name, "agent session", rec.agent_session_id, want });
        if (e.block) |want| if (!eql(u8, want, rec.block_id)) return r.fail(stale, .{ rec.name, "pane", rec.block_id, want });
    }
};

pub fn stop(i: Instance, name: []const u8, keep_tab: bool, confirmed: Expected) !StopResult {
    const r = i.r;
    try validName(r, name);
    const held = try state.lock(r, try r.path(&.{ i.base_state, "workers.lock" }), true);
    defer held.close(r.io);
    const path = try receiptPath(i, name);
    const rec = try readWorker(i, name);
    // The receipt cannot change while this command holds workers.lock.
    try confirmed.check(r, rec);
    if (!eql(u8, rec.phase, "launched")) return r.fail("worker receipt is not a confirmed launch; inspect before retrying", .{});
    if (rec.block_id.len > 0 and eql(u8, host.callerPane(i), rec.block_id)) {
        return r.fail("worker stop cannot run inside the worker's own pane", .{});
    }
    const terminal = try host.read(i);
    if (!rec.terminal.same(terminal.owned)) return r.fail("worker belongs to another terminal; refusing to stop it", .{});
    var observation = try Observation.init(terminal);
    switch (try observation.membership(rec)) {
        .uncertain => return r.fail("worker location uncertain; kept its receipt", .{}),
        .present => {},
        .absent => {
            if (rec.claim) |owner| if (try owner.alive(i)) return r.fail("worker owner still alive; kept its receipt", .{});
            try clearReceipt(i, rec, name, path);
            return .{
                .name = name,
                .phase = "cleared",
                .session_id = rec.session_id,
                .window_id = rec.window_id,
                .block_id = rec.block_id,
                .note = "Worker pane is already gone; removed its stale receipt.",
            };
        },
    }
    var terminated_pid: i32 = 0;
    const pane = try terminal.guard(rec.session_id, rec.window_id, rec.block_id, rec.title);
    const observed = try terminal.foreground(rec.session_id, pane);
    {
        const p = observed.foreground;
        const prog = if (p.argv0.len > 0) p.argv0 else p.name;
        if (p.pid <= 1 or prog.len == 0) return r.fail("cannot confirm worker foreground; kept its receipt", .{});
        if (rec.claim) |owner| {
            if (try owner.alive(i) and owner.pid != p.pid) return r.fail("worker owner is not foreground; kept its receipt", .{});
        }
        if (@import("detection.zig").shellProgram(std.fs.path.basename(prog)) == null) {
            const expected = std.fs.path.basename(agents.executable(i.config, rec.agent.program));
            if (!eql(u8, p.cwd, rec.cwd) or !eql(u8, std.fs.path.basename(prog), expected) or !start.managerAlive(i, p.pid)) return r.fail("worker foreground changed; refusing signal", .{});
            if (rec.claim) |owner| if (owner.pid != p.pid or !try owner.alive(i)) return r.fail("worker owner changed; refusing signal", .{});
            const pid = try std.fmt.allocPrint(r.a, "{d}", .{p.pid});
            const ps = &[_][]const u8{ "-p", pid, "-o", "lstart=" };
            const original_birth = try i.command("/bin/ps", ps);
            const comm = std.mem.trim(u8, try i.command("/bin/ps", &.{ "-p", pid, "-o", "comm=" }), " \r\n\t");
            const again = (try terminal.foreground(rec.session_id, try terminal.guard(rec.session_id, rec.window_id, rec.block_id, rec.title))).foreground;
            if (!eql(u8, std.fs.path.basename(comm), expected) or !eql(u8, again.argv0, p.argv0) or !eql(u8, again.name, p.name) or again.pid != p.pid or !eql(u8, again.cwd, p.cwd) or original_birth.len == 0 or !eql(u8, original_birth, try i.command("/bin/ps", ps))) return r.fail("worker PID changed; refusing signal", .{});
            terminated_pid = p.pid;
            try std.posix.kill(p.pid, .TERM);
            const deadline = r.now() + (i.config.restart.timeout_seconds orelse 30);
            while (start.managerAlive(i, p.pid)) {
                if (r.now() >= deadline) return r.fail("worker process {d} did not exit before timeout; inspect the tab", .{p.pid});
                try std.Io.sleep(r.io, .fromMilliseconds(50), .awake);
            }
        }
    }
    _ = try terminal.guard(rec.session_id, rec.window_id, rec.block_id, rec.title);
    const closed = !keep_tab;
    const note: []const u8 = if (terminated_pid > 0) "Terminated the worker and removed its receipt." else "Worker process was already exited; removed its receipt.";
    if (closed) try (try host.mutation(i)).closeTab(rec.session_id, rec.window_id, rec.block_id, rec.title);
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
