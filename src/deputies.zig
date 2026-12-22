// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const state = @import("util").files;
const start = @import("start.zig");
const host = @import("terminal_host.zig");
const tasks = @import("tasks.zig");
const reports = @import("reports.zig");
const process = @import("process.zig");
const List = std.array_list.Managed([]const u8);
const eql = std.mem.eql;
pub fn mainOnly(i: Instance) !void {
    if (i.deputy.len != 0) return i.r.fail("Only the main manager may perform this command", .{});
}
pub fn coordinationSession(i: Instance) !host.Session {
    const terminal = try host.read(i);
    const list = try terminal.groups();
    var sid: []const u8 = "";
    for (list) |s| if (eql(u8, s.label, i.config.rex.session_label)) {
        if (sid.len != 0) return i.r.fail("multiple coordination sessions", .{});
        sid = s.session_id;
    };
    if (sid.len == 0) return i.r.fail("run start first: expected exactly one coordination session", .{});
    var session = try terminal.snapshot(sid);
    session.session_id = sid;
    return session;
}
fn tab(i: Instance, name: []const u8) ![]const u8 {
    return std.mem.concat(i.r.a, u8, &.{ i.config.rex.deputy_tab_prefix, name });
}
fn hasWindow(i: Instance, s: host.Session, name: []const u8) !bool {
    const label = try tab(i, name);
    for (s.windows) |w| if (eql(u8, label, w.label)) return true;
    return false;
}
fn mutate(i: Instance, id: []const u8, args: []const []const u8) !void {
    _ = try i.command(i.config.tools.br, try std.mem.concat(i.r.a, []const u8, &.{ &.{ "update", id }, args }));
}
fn within(id: []const u8, epic: []const u8) bool {
    return eql(u8, id, epic) or (id.len > epic.len and std.mem.startsWith(u8, id, epic) and id[epic.len] == '.');
}
pub const Appointment = struct {
    block_id: []const u8,
    deputy: []const u8,
    initiatives: []const []const u8,
    intercom_name: []const u8,
    note: []const u8,
    projects: []const []const u8,
    reassigned: []const []const u8,
    session_id: []const u8,
    window_id: []const u8,
};
pub fn appoint(i: Instance, name: []const u8, epics: []const []const u8, projects: []const []const u8) !Appointment {
    const r = i.r;
    try mainOnly(i);
    try @import("instance.zig").validDeputy(r, name);
    if (epics.len == 0) return r.fail("name at least one initiative (epic)", .{});
    const held = try state.lock(r, try r.path(&.{ i.base_state, "ownership.lock" }), true);
    defer held.close(r.io);
    const s = try coordinationSession(i);
    if (try hasWindow(i, s, name)) return r.fail("deputy tab already exists; inspect it first", .{});
    var owners = try tasks.owners(i);
    for (epics) |id| {
        const shown = try tasks.br(i, &.{ "show", id });
        if (shown.len != 1 or !eql(u8, shown[0].issue_type, "epic")) return r.fail("{s} is not an initiative (epic)", .{id});
        var it = owners.iterator();
        while (it.next()) |entry| if (!eql(u8, entry.value_ptr.*, name) and (within(entry.key_ptr.*, id) or within(id, entry.key_ptr.*))) return r.fail("{s} already belongs to deputy {s}", .{ entry.key_ptr.*, entry.value_ptr.* });
    }
    const occupied = try @import("projects_watch.zig").ownedProjects(i);
    for (projects) |p| {
        try reports.validFolder(r, p);
        const path = try reports.reportPath(i, &.{p});
        const stat = std.Io.Dir.cwd().statFile(r.io, path, .{}) catch return r.fail("No projects/{s} folder", .{p});
        if (stat.kind != .directory) return r.fail("No projects/{s} folder", .{p});
        if (occupied.contains(p)) return r.fail("projects/{s} already belongs to a deputy", .{p});
    }
    const deputy = try @import("instance.zig").deputyScope(i, name);
    _ = try start.readReceipt(deputy);
    const prompt = try start.managerPrompt(deputy);
    const active = try tasks.br(i, &.{ "list", "--status", "in_progress", "--assignee", i.main_actor });
    for (epics) |id| {
        try mutate(i, id, &.{ "--add-label", try std.mem.concat(r.a, u8, &.{ "jeeves:deputy:", name }) });
        try owners.put(id, name);
    }
    try state.atomicJSON(r, try deputy.state("projects.json"), .{ .projects = projects });
    var moved = List.init(r.a);
    for (active) |task| if (eql(u8, tasks.owner(task.id, owners), name)) {
        try mutate(i, task.id, &.{ "--assignee", deputy.config.identity.actor });
        try moved.append(task.id);
    };
    const receipt = try launch(deputy, s, epics, prompt);
    return .{ .deputy = name, .intercom_name = deputy.config.identity.name, .initiatives = epics, .projects = projects, .reassigned = moved.items, .session_id = receipt.session_id, .window_id = receipt.window_id, .block_id = receipt.block_id, .note = receipt.note };
}

pub fn initiatives(i: Instance) ![]const []const u8 {
    var map = try tasks.owners(i);
    var it = map.iterator();
    var epics = List.init(i.r.a);
    while (it.next()) |entry| if (eql(u8, entry.value_ptr.*, i.deputy)) {
        try epics.append(entry.key_ptr.*);
    };
    if (epics.items.len == 0) return i.r.fail("deputy has no registered initiatives", .{});
    reports.sort(epics.items);
    return epics.items;
}
pub fn launch(i: Instance, s: host.Session, epics: []const []const u8, prompt: []const u8) !start.Receipt {
    const r = i.r;
    const name = i.deputy;
    if (name.len == 0 or try hasWindow(i, s, name)) return r.fail("expected an absent deputy tab", .{});
    const session = try i.config.agents.deputy.freshSession(r, "jeeves-deputy-");
    try state.atomicJSON(r, try i.state("manager.json"), start.Receipt{ .agent_session_id = session, .terminal = (try host.selection(i)).terminal, .phase = "launching", .cwd = i.root, .started_at = r.now(), .note = "Ownership transferred; inspect ledger and terminal before retrying any failed launch." });
    const agents = @import("agents.zig");
    const deputy_agent = i.config.agents.deputy;
    const deputy_trigger = try std.fmt.allocPrint(r.a, "You are deputy '{s}', owning initiatives {s}. Follow Startup; do not triage inbox or appoint or release deputies.", .{ name, try std.mem.join(r.a, ", ", epics) });
    const deputy_argv = try agents.managerArgv(i, deputy_agent, i.config.identity.name, session, prompt, deputy_trigger);
    const payload = try std.mem.concat(r.a, []const u8, &.{ try process.terminalEnv(r), &.{try std.mem.concat(r.a, u8, &.{ "JEEVES_DEPUTY=", name })}, deputy_argv });
    const created = (try host.mutation(i)).launch(.{ .group = s.session_id, .label = try tab(i, name), .cwd = i.root, .argv = payload }) catch |err| return r.fail("ownership transferred; inspect before retrying: {s}", .{r.diagnostic orelse @import("errors.zig").reason(err)});
    const receipt: start.Receipt = .{ .agent_session_id = session, .terminal = created.location.terminal, .phase = "launched", .session_id = created.location.group, .window_id = created.location.tab, .block_id = created.location.pane, .cwd = i.root, .started_at = r.now(), .note = "Verify deputy and watcher before relying on them." };
    try state.atomicJSON(r, try i.state("manager.json"), receipt);
    return receipt;
}
const Pulse = struct { name: []const u8, checked_at: f64 = 0, missed: u8 = 0 };
pub fn checkHeartbeats(i: Instance, events: []const u8) !void {
    const r = i.r;
    const dir = try i.state("deputies");
    const names = @import("vcs.zig").directories(i, dir) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };
    const path = try i.state("deputy-pulses.json");
    const prior: []const Pulse = if (try r.read(path)) |bytes| try r.json([]Pulse, bytes) else &.{};
    var pulses: std.array_list.Managed(Pulse) = .init(r.a);
    for (names) |name| {
        const guard = r.guardDiagnostic();
        defer guard.deinit();
        const d = @import("instance.zig").deputyScope(i, name) catch continue;
        if ((try r.read(try d.state("projects.json"))) == null) continue;
        var p = for (prior) |old| {
            if (eql(u8, name, old.name)) break old;
        } else Pulse{ .name = name };
        const h = @import("watch.zig").readHeartbeat(d) catch null;
        if (h != null and h.?.enabled and h.?.checked_at > p.checked_at) {
            p.checked_at = h.?.checked_at;
            p.missed = 0;
        } else if (p.missed < 3) {
            p.missed += 1;
            if (p.missed == 3) try state.appendJSON(r, events, .{ .event = "deputy-gone", .deputy = name, .enqueued_at = r.now(), .last_heartbeat = p.checked_at });
        }
        try pulses.append(p);
    }
    try state.atomicJSON(r, path, pulses.items);
}
pub const Release = struct { deputy: []const u8, initiatives: []const []const u8, reassigned: []const []const u8 };
pub fn release(i: Instance, name: []const u8) !Release {
    const r = i.r;
    try mainOnly(i);
    try @import("instance.zig").validDeputy(r, name);
    const held = try state.lock(r, try r.path(&.{ i.base_state, "ownership.lock" }), true);
    defer held.close(r.io);
    const s = try coordinationSession(i);
    if (try hasWindow(i, s, name)) return r.fail("Close the deputy tab before releasing its work", .{});
    var owners = try tasks.owners(i);
    var epics = List.init(r.a);
    var it = owners.iterator();
    while (it.next()) |entry| if (eql(u8, entry.value_ptr.*, name)) {
        try epics.append(entry.key_ptr.*);
    };
    reports.sort(epics.items);
    const active = try tasks.br(i, &.{ "list", "--status", "in_progress", "--assignee", try std.fmt.allocPrint(r.a, "{s}-{s}", .{ i.main_actor, name }) });
    var moved = List.init(r.a);
    for (active) |task| {
        try mutate(i, task.id, &.{ "--assignee", i.main_actor });
        try moved.append(task.id);
    }
    for (epics.items) |id| try mutate(i, id, &.{ "--remove-label", try std.mem.concat(r.a, u8, &.{ "jeeves:deputy:", name }) });
    std.Io.Dir.cwd().deleteFile(r.io, try r.path(&.{ i.base_state, "deputies", name, "projects.json" })) catch |err| switch (err) {
        error.FileNotFound => {},
        else => return err,
    };
    return .{ .deputy = name, .initiatives = epics.items, .reassigned = moved.items };
}
