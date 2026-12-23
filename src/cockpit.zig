// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const host = @import("terminal_host.zig");
const Instance = @import("instance.zig").Instance;
const Options = @import("cli.zig").Options;
const Str = []const u8;
const eql = std.mem.eql;
const creator = "org.jeeves.cockpit";
const board = creator ++ ".board";

pub fn open(i: Instance, o: Options) bool {
    const view = o.view() orelse return false;
    if (o.plain or o.json or i.r.env.get("JEEVES_HOST") != null or host.callerPane(i).len == 0 or !(std.Io.File.stdout().isTty(i.r.io) catch false)) return false;
    const guard = i.r.guardDiagnostic();
    defer guard.deinit();
    return dispatch(i, o, view) catch false;
}
fn dispatch(i: Instance, o: Options, view: Str) !bool {
    const h = try host.read(i);
    var here = h.current();
    if (here.group.len == 0) here.group = try h.callerSession(here.pane);
    if (here.group.len == 0 or h.host_id.len == 0) return false;
    const Creator = struct { name: Str, host_id: Str, flavors: []struct { flavor: Str } };
    const list = try i.r.json(struct { creators: []Creator }, try h.api("block_creator.list", struct {}{}));
    const connected = outer: for (list.creators) |c| {
        if (!eql(u8, c.name, creator) or !eql(u8, c.host_id, h.host_id)) continue;
        for (c.flavors) |f| if (eql(u8, f.flavor, board)) break :outer true;
    } else false;
    if (!connected) return false;
    for ((try h.snapshot(here.group)).windows) |win| {
        const anchor_here = outer: for (win.layers) |layer| {
            for (layer.blocks) |b| if (eql(u8, b.block_id, here.pane) and b.classify(h) == .terminal) break :outer true;
        } else false;
        if (!anchor_here) continue;
        const args = .{
            .source_session_id = here.group,
            .source_window_id = win.window_id,
            .source_block_id = here.pane,
            .client_id = i.r.env.get("REX_CLIENT_ID") orelse "",
            .session_id = here.group,
            .host_id = h.host_id,
            .view = view,
            .command = @tagName(o.command),
            .project = o.project,
            .decisions = o.decisions,
            .needs_you = o.needs_you,
            .commits = o.commits,
            .dedicated = true,
        };
        const name = switch (o.command) {
            .projects => if (o.project.len == 0) "Projects" else o.project,
            .unread => "Unread",
            .tasks, .status => "Tasks",
            .@"local-changes" => "Local Changes",
            .housekeeping => "Housekeeping",
            else => unreachable,
        };
        const label = try std.mem.concat(i.r.a, u8, &.{ "Jeeves: ", name[0..@min(name.len, 120)] });
        const response = try h.api("session.new_window", .{
            .session_id = here.group,
            .window_label = label,
            .focus = true,
            .layout = .{ .block = .{ .flavor = board, .label = label, .options = args } },
        });
        const window = try i.r.json(struct { window_id: Str, block_ids: []Str }, response);
        if (window.block_ids.len != 1 or window.block_ids[0].len == 0) return false;
        _ = try h.api("session.focus_block", .{ .session_id = here.group, .block_id = window.block_ids[0] });
        // The tab exists even when Remote Control is disabled. Do not
        // fall through to a second, plain rendering on app refusal.
        selectApps(i, h, args.client_id, here.group, window.window_id) catch {};
        return true;
    }
    return false;
}

fn selectApps(i: Instance, h: host.Host, origin: Str, session: Str, window: Str) !void {
    const Client = struct { client_id: Str };
    const apps: []const Client = if (origin.len != 0)
        &.{.{ .client_id = origin }}
    else
        (try i.r.json(struct { clients: []Client }, try h.api("client.list", .{ .session_id = session, .kinds = .{"app"} }))).clients;
    for (apps) |app| {
        const raw = h.api("client.inspect", app) catch continue;
        const info = i.r.json(struct { actions: []struct { name: Str } }, raw) catch continue;
        for (info.actions) |action| {
            if (!eql(u8, action.name, "session.select")) continue;
            _ = h.api("client.perform", .{ .client_id = app.client_id, .action = action.name, .args = .{ .session_id = session, .window_id = window } }) catch {};
            break;
        }
    }
}
