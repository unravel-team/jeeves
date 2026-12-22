// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const state = @import("util").files;
const host = @import("terminal_host.zig");
const deputies = @import("deputies.zig");
const template = @import("template.zig");
pub const tab = "Jeeves watchdog";
const Category = enum { @"stall-or-drift", @"over-engineering", @"under-specified-major-call" };
const Alert = struct { revision: []const u8, category: Category };
pub const Task = struct { assignee: []const u8, coordinator: []const u8, id: []const u8, inbox: []const u8, title: []const u8, already_alerted: []const Alert = &.{} };

// A delivered message is the receipt. Keep only this task's latest distinct keys.
fn delivered(i: Instance, inbox: []const u8, task: []const u8) ![]const Alert {
    const r = i.r;
    const file = std.Io.Dir.cwd().openFile(r.io, inbox, .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => return &.{},
        else => return err,
    };
    defer file.close(r.io);
    var buf: [65536]u8 = undefined;
    const offset = (try file.length(r.io)) -| buf.len;
    const n = try file.readPositionalAll(r.io, &buf, offset);
    var lines = std.mem.splitBackwardsScalar(u8, buf[0..n], '\n');
    var keys: std.ArrayList(Alert) = .empty;
    while (lines.next()) |line| {
        if (offset != 0 and line.ptr == buf[0..].ptr) break;
        const Message = struct { event: []const u8, from: []const u8, text: []const u8 };
        const msg = std.json.parseFromSlice(Message, r.a, line, .{ .ignore_unknown_fields = true }) catch continue;
        defer msg.deinit();
        if (!std.mem.eql(u8, msg.value.event, "message") or !std.mem.eql(u8, msg.value.from, tab)) continue;
        var fields = std.mem.splitScalar(u8, std.mem.sliceTo(msg.value.text, '\n'), ' ');
        if (!std.mem.eql(u8, fields.next() orelse continue, "watchdog") or !std.mem.eql(u8, fields.next() orelse continue, task)) continue;
        const rev = fields.next() orelse continue;
        if (rev.len == 0 or rev.len > 64 or std.mem.indexOfNone(u8, rev, "0123456789abcdef-") != null) continue;
        const cat = std.meta.stringToEnum(Category, fields.next() orelse continue) orelse continue;
        if (fields.next() != null) continue;
        for (keys.items) |key| {
            if (key.category == cat and std.mem.eql(u8, key.revision, rev)) break;
        } else try keys.append(r.a, .{ .revision = try r.a.dupe(u8, rev), .category = cat });
        if (keys.items.len == 12) break;
    }
    return keys.items;
}
const workers = @import("workers.zig");
pub const Run = struct {
    claim: ?workers.Claim = null,
    attached_at: ?f64 = null,
    agent: ?@import("agents.zig").Agent = null,
    agent_session_id: ?[]const u8 = null,
    block_id: ?[]const u8 = null,
    phase: []const u8 = "idle",
    run: ?[]const u8 = null,
    session_id: ?[]const u8 = null,
    started_at: ?f64 = null,
    tasks: ?[]Task = null,
    terminal: ?host.Ownership = null,
    window_id: ?[]const u8 = null,
};
// The watchdog runs outside worker exec. Bind its owner to this run only.
pub fn attach(i: Instance) !void {
    const r = i.r;
    const held = try state.lock(r, try i.state("watchdog.lock"), true);
    defer held.close(r.io);
    const path = try i.state("watchdog.json");
    var run = try r.json(Run, try r.readRequired(path));
    const pid = std.fmt.parseInt(i32, r.env.get("JEEVES_WORKER_PID") orelse "", 10) catch 0;
    if (pid <= 1 or !std.mem.eql(u8, run.agent_session_id orelse return error.InvalidIdentity, r.env.get("JEEVES_WORKER_SESSION_ID") orelse ""))
        return r.fail("watchdog identity does not match the current run", .{});
    if (run.claim) |owner| {
        if (owner.pid == pid and try owner.alive(i)) return;
        return r.fail("watchdog already claimed", .{});
    }
    run.claim = .{ .pid = pid, .started = try workers.birth(i, pid), .session_id = run.session_id orelse "", .block_id = run.block_id orelse "" };
    run.attached_at = r.now();
    try state.atomicJSON(r, path, run);
}

pub fn dispatch(i: Instance) !Run {
    const r = i.r;
    try deputies.mainOnly(i);
    const held = try state.lock(r, try i.state("watchdog.lock"), true);
    defer held.close(r.io);
    var selected: std.array_list.Managed(Task) = .init(r.a);
    const prefix = try std.mem.concat(r.a, u8, &.{ i.main_actor, "-" });
    for (try @import("tasks.zig").br(i, &.{ "list", "--status", "in_progress" })) |task| {
        var name: []const u8 = "";
        var inbox = try i.state("intercom/inbox.jsonl");
        if (std.mem.eql(u8, task.assignee, i.main_actor)) name = i.main_name else if (std.mem.startsWith(u8, task.assignee, prefix)) {
            const deputy = task.assignee[prefix.len..];
            const guard = r.guardDiagnostic();
            defer guard.deinit();
            @import("instance.zig").validDeputy(r, deputy) catch continue;
            name = try std.mem.concat(r.a, u8, &.{ i.main_name, "-", deputy });
            inbox = try r.path(&.{ i.base_state, "deputies", deputy, "intercom/inbox.jsonl" });
        }
        const parked = for (task.labels orelse &.{}) |label| {
            if (std.mem.eql(u8, label, "jeeves:needs-review") or std.mem.eql(u8, label, "jeeves:needs-you")) break true;
        } else false;
        if (name.len > 0 and !parked) try selected.append(.{ .id = task.id, .title = task.title, .assignee = task.assignee, .coordinator = name, .inbox = inbox, .already_alerted = try delivered(i, inbox, task.id) });
    }
    if (selected.items.len == 0) return .{};
    if (@import("agents.zig").executable(i.config, i.config.agents.watchdog.program).len == 0) return r.fail("watchdog executable is required for active work", .{});
    const path = try i.state("watchdog.json");
    const prior: Run = if (try r.read(path)) |bytes| try r.json(Run, bytes) else .{};
    if (prior.terminal) |owned| try host.validateReceipt(i, owned, "watchdog.json");
    const s = try deputies.coordinationSession(i);
    var close_id: ?[]const u8 = null;
    for (s.windows) |w| if (std.mem.eql(u8, w.label, tab)) {
        const terminal = try host.read(i);
        if (prior.terminal == null or !prior.terminal.?.same(terminal.owned) or close_id != null or !std.mem.eql(u8, w.window_id, prior.window_id orelse "") or !std.mem.eql(u8, s.session_id, prior.session_id orelse "")) return r.fail("unowned or altered watchdog tab; inspect before replacing", .{});
        _ = terminal.requireSolePane(s, w.window_id, prior.block_id orelse "", tab) catch return r.fail("unowned or altered watchdog tab; inspect before replacing", .{});
        close_id = w.window_id;
    };
    if (close_id == null and prior.block_id != null and !try (try host.read(i)).gone(prior.block_id.?)) return r.fail("watchdog moved; inspect before replacing", .{});
    var random: [6]u8 = undefined;
    try r.io.randomSecure(&random);
    const id = try std.fmt.allocPrint(r.a, "{x}", .{&random});
    var run: Run = .{ .agent = @import("agents.zig").selected(i.config.agents.watchdog), .agent_session_id = try i.config.agents.watchdog.sessionID(r, try std.mem.concat(r.a, u8, &.{ "jeeves-watchdog-", id })), .terminal = (try host.selection(i)).terminal, .phase = "launching", .run = id, .tasks = selected.items, .started_at = r.now(), .session_id = s.session_id };
    var values: std.StringHashMap([]const u8) = .init(r.a);
    try values.put("State", i.base_state);
    try values.put("Root", i.root);
    try values.put("Br", try template.shellQuote(r, i.config.tools.br));
    try values.put("TerminalGuide", host.guide(i));
    const prompt = try std.fmt.allocPrint(r.a, "{s}\n## This run\n\n```json\n{s}\n```\n", .{ try template.render(r, @embedFile("assets/watchdog.md"), values), try std.json.Stringify.valueAlloc(r.a, run, .{ .whitespace = .indent_2, .emit_null_optional_fields = false }) });
    if (close_id) |id_| try (try host.mutation(i)).closeTab(s.session_id, id_, prior.block_id orelse "", tab);
    // The previous pane is gone. Only this locked dispatcher creates watchdog rules.
    try std.Io.Dir.cwd().deleteTree(r.io, try r.path(&.{ i.base_state, "watchdog/agy" }));
    // Retain launch identity across hourly replacement so its automated output
    // cannot keep the session-learning inactivity timer alive forever.
    if (!std.mem.eql(u8, i.config.agents.watchdog.program, "agy")) try state.appendJSON(r, try i.state("watchdog-sessions.jsonl"), .{ .session_id = run.agent_session_id.? });
    try state.atomicJSON(r, path, run);
    const agents = @import("agents.zig");
    const rules_dir = if (std.mem.eql(u8, i.config.agents.watchdog.program, "agy"))
        try agents.writeRules(r, try r.path(&.{ i.base_state, "watchdog", "agy", id }), try agents.agyWorkerInstructions(i))
    else
        "";
    // Watchdogs use watchdog.json, not worker launch intents.
    const identity = "export JEEVES_WORKER_NAME=\"$1\" JEEVES_WORKER_SESSION_ID=\"$2\" JEEVES_WORKER_PID=\"$$\"; shift 2; exec \"$@\"";
    const payload = try std.mem.concat(r.a, []const u8, &.{ try @import("process.zig").terminalEnv(r), &.{ "/bin/sh", "-c", identity, "jeeves-watchdog", tab, run.agent_session_id.? }, try agents.workerArgvWithRules(i, i.config.agents.watchdog, tab, run.agent_session_id.?, if (rules_dir.len != 0) try std.mem.concat(r.a, u8, &.{ "Jeeves automated session v1: watchdog\n", prompt }) else prompt, .{ .rules_dir = rules_dir, .session = .{ .role = .watchdog } }) });
    const created = try (try host.mutation(i)).launch(.{ .group = s.session_id, .label = tab, .cwd = i.root, .argv = payload });
    run.phase = "launched";
    run.window_id = created.location.tab;
    run.block_id = created.location.pane;
    try state.atomicJSON(r, path, run);
    return run;
}
