// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const state = @import("state.zig");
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
    var deputy = i;
    deputy.deputy = name;
    deputy.config.state_dir = try r.path(&.{ i.base_state, "deputies", name });
    deputy.config.identity.actor = try std.fmt.allocPrint(r.a, "{s}-{s}", .{ i.config.identity.actor, name });
    deputy.config.identity.name = try std.fmt.allocPrint(r.a, "{s}-{s}", .{ i.config.identity.name, name });
    if (i.config.identity.session_id.len != 0) deputy.config.identity.session_id = try std.fmt.allocPrint(r.a, "{s}-deputy-{s}", .{ i.config.identity.session_id, name });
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
    try state.atomicJSON(r, try deputy.state("manager.json"), start.Receipt{ .terminal = (try host.selection(i)).terminal, .phase = "launching", .cwd = i.root, .started_at = r.now(), .note = "Ownership transferred; inspect ledger and terminal before retrying any failed launch." });
    const agents = @import("agents.zig");
    const deputy_agent = i.config.agents.deputy;
    const is_agy = eql(u8, deputy_agent.program, "agy");
    const deputy_trigger = try std.fmt.allocPrint(r.a, "You are deputy '{s}', owning initiatives {s}. Follow Startup; do not triage inbox or appoint/release/restart managers.", .{ name, try std.mem.join(r.a, ", ", epics) });
    const deputy_argv = if (is_agy) blk: {
        const rules_dir = try agents.writeRules(r, try deputy.state("agy/manager"), prompt);
        var dirs: std.array_list.Managed([]const u8) = .init(r.a);
        try dirs.appendSlice(&.{ rules_dir, i.base_state });
        if (i.config.log_dir.len != 0) try dirs.append(i.config.log_dir);
        break :blk try agents.argvWithExtra(r, i.config, deputy_agent, deputy.config.identity.name, "", "", deputy_trigger, .{ .add_dirs = dirs.items, .mode = "accept-edits" });
    } else try agents.argv(r, i.config, deputy_agent, deputy.config.identity.name, "", prompt, deputy_trigger);
    const payload = try std.mem.concat(r.a, []const u8, &.{ try process.terminalEnv(r), &.{try std.mem.concat(r.a, u8, &.{ "JEEVES_DEPUTY=", name })}, deputy_argv });
    const created = (try host.mutation(i)).launch(.{ .group = s.session_id, .label = try tab(i, name), .cwd = i.root, .argv = payload }) catch |err| return r.fail("ownership transferred; inspect before retrying: {s}", .{r.diagnostic orelse @import("errors.zig").reason(err)});
    if (created.window_id.len == 0 or created.block_ids.len != 1) return r.fail("ambiguous deputy terminal; inspect before retrying", .{});
    const receipt: start.Receipt = .{ .terminal = (try host.selection(i)).terminal, .phase = "launched", .session_id = s.session_id, .window_id = created.window_id, .block_id = created.block_ids[0], .cwd = i.root, .started_at = r.now(), .note = if (is_agy) "Verify deputy Antigravity CLI and watcher before relying on it." else "Verify deputy Claude and watcher before relying on it." };
    try state.atomicJSON(r, try deputy.state("manager.json"), receipt);
    return .{ .deputy = name, .intercom_name = deputy.config.identity.name, .initiatives = epics, .projects = projects, .reassigned = moved.items, .session_id = receipt.session_id, .window_id = receipt.window_id, .block_id = receipt.block_id, .note = receipt.note };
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
