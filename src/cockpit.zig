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
    const args = .{ .client_id = i.r.env.get("REX_CLIENT_ID") orelse "", .session_id = here.group, .host_id = h.host_id, .view = view, .command = @tagName(o.command), .project = o.project, .decisions = o.decisions, .needs_you = o.needs_you, .commits = o.commits };
    for ((try h.snapshot(here.group)).windows) |win| {
        const anchor_here = outer: for (win.layers) |layer| {
            for (layer.blocks) |b| if (eql(u8, b.block_id, here.pane) and b.classify(h) == .terminal) break :outer true;
        } else false;
        if (!anchor_here) continue;
        var existing: ?Str = null;
        for (win.layers) |layer| for (layer.blocks) |b| {
            if (eql(u8, b.flavor, board)) {
                if (existing != null or b.availability != null or !eql(u8, b.creator_name, creator) or !eql(u8, b.host_id, h.host_id)) return false;
                existing = b.block_id;
            }
        };
        const name = switch (o.command) {
            .projects => if (o.project.len == 0) "Reports" else o.project,
            .unread => "Unread",
            .tasks, .status => "Work",
            .@"local-changes" => "Local Changes",
            .housekeeping => "Housekeeping",
            else => unreachable,
        };
        const label = try std.mem.concat(i.r.a, u8, &.{ "Jeeves: ", name[0..@min(name.len, 120)] });
        if (existing) |id| {
            _ = try h.api("block.method", .{ .session_id = here.group, .block_id = id, .method = "show", .args = args });
            _ = try h.api("session.focus_block", .{ .session_id = here.group, .block_id = id });
        } else {
            const response = try h.api("session.new_split", .{ .session_id = here.group, .anchor_id = here.pane, .direction = "horizontal", .side = "after", .focus = true, .layout = .{ .block = .{ .flavor = board, .label = label, .options = args } } });
            const split = try i.r.json(struct { block_ids: []Str }, response);
            if (split.block_ids.len != 1 or split.block_ids[0].len == 0) return false;
            _ = try h.api("session.focus_block", .{ .session_id = here.group, .block_id = split.block_ids[0] });
        }
        // A split's block label does not name the enclosing Rex window.
        if (win.label.len == 0 or (std.mem.startsWith(u8, win.label, "Window ") and eql(u8, win.label[7..], win.window_id))) {
            _ = h.api("session.set_window_label", .{ .session_id = here.group, .window_id = win.window_id, .label = label }) catch return true;
        }
        return true;
    }
    return false;
}
