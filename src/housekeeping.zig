// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const inventory = @import("inventory.zig");
const workspaces = @import("workspaces.zig");
const host = @import("terminal_host.zig");
const Str = []const u8;
const eql = std.mem.eql;
const Item = struct {
    id: Str,
    kind: Str,
    path: Str = "",
    status: Str,
    summary: Str,
    safe_actions: []const Str = &.{},
};
fn items(i: Instance, data: inventory.Result) ![]Item {
    var rows: std.array_list.Managed(Item) = .init(i.r.a);
    const clear = data.errors.len == 0;
    for (data.tabs) |s| {
        if (s.empty) try rows.append(.{ .kind = "session", .id = s.session_id, .status = "empty", .summary = s.session, .safe_actions = if (clear and !eql(u8, s.session_id, (try host.caller(i)).group) and !eql(u8, s.session, i.config.rex.session_label)) &.{"kill-session"} else &.{} });
        for (s.windows) |w| {
            const idle = !w.protected and w.blocks.len == 1 and w.blocks[0].idle_shell;
            const busy = for (w.beads) |b| {
                if (!eql(u8, b.status, "closed")) break true;
            } else false;
            try rows.append(.{ .id = w.window_id, .kind = "tab", .path = if (w.blocks.len == 1) w.blocks[0].cwd else "", .status = if (w.protected) "protected" else if (idle) "idle" else "busy", .summary = w.label, .safe_actions = if (clear and idle and !busy) &.{"close-tab"} else &.{} });
        }
    }
    for (data.workspaces) |w| {
        const obj = w.object;
        if (obj.contains("branch")) continue;
        const p = obj.get("path").?;
        const path = if (p == .string) p.string else "";
        const name = obj.get("name").?;
        const repo = obj.get("repo").?.string;
        const forgotten = if (obj.get("forgotten_workspace")) |f| f.bool else false;
        const landed = if (obj.get("unlanded_commits")) |c| c == .array and c.array.items.len == 0 and obj.get("clean").?.bool else false;
        const free = clear and path.len > 0 and !eql(u8, path, repo) and !@import("vcs.zig").contained(path, i.root) and !obj.get("in_use_by_tab").?.bool and !obj.get("kept_by_jeeves_config").?.bool and obj.get("open_beads").?.array.items.len == 0;
        try rows.append(.{ .id = if (path.len > 0) path else try std.mem.concat(i.r.a, u8, &.{ repo, ":", name.string }), .kind = "workspace", .path = path, .summary = if (name == .string) name.string else repo, .status = if (forgotten) "forgotten" else if (!obj.get("exists").?.bool) "dangling" else if (landed) "landed" else "retained", .safe_actions = if (free and forgotten) &.{"trash-workspace"} else if (free and landed and std.mem.indexOfNone(u8, name.string, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-") == null) &.{"forget-workspace"} else &.{} });
    }
    return rows.items;
}
fn act(i: Instance, data: inventory.Result, rows: []Item, id: Str, kind: Str) !void {
    var target: ?Item = null;
    for (rows) |row| if (eql(u8, row.id, id)) {
        if (target != null) return i.r.fail("ambiguous target", .{});
        target = row;
    };
    const row = target orelse return i.r.fail("target not found", .{});
    if (row.safe_actions.len != 1 or !eql(u8, row.safe_actions[0], kind)) return i.r.fail("action not safe for this target", .{});
    if (eql(u8, kind, "kill-session")) return (try host.mutation(i)).killEmpty(id);
    if (eql(u8, kind, "close-tab")) {
        for (data.tabs) |s| for (s.windows) |win| {
            if (!eql(u8, win.window_id, id)) continue;
            const terminal = try host.mutation(i);
            const b = win.blocks[0];
            const pane = try terminal.guard(s.session_id, id, b.block_id, win.label);
            const p = (try terminal.foreground(s.session_id, pane)).foreground;
            if (p.pid <= 1 or !eql(u8, p.cwd, b.cwd) or !eql(u8, std.fs.path.basename(if (p.argv0.len > 0) p.argv0 else p.name), b.program)) return i.r.fail("tab foreground changed", .{});
            return terminal.closeTab(s.session_id, id, b.block_id, win.label);
        };
        unreachable;
    }
    const repo = for (data.workspaces) |w| {
        const p = w.object.get("path").?;
        if (p == .string and eql(u8, p.string, id)) break w.object.get("repo").?.string;
    } else unreachable;
    const forget = eql(u8, kind, "forget-workspace");
    const listing = try workspaces.workspaceList(i, repo);
    var lines = std.mem.tokenizeScalar(u8, listing, '\n');
    var found = false;
    var root_seen = false;
    while (lines.next()) |line| {
        const sep = std.mem.indexOfScalar(u8, line, '\t') orelse return error.InvalidWorkspaceList;
        const name = line[0..sep];
        const path = line[sep + 1 ..];
        if (path.len == 0) return i.r.fail("cannot verify workspace paths", .{});
        const canonical = try @import("instance.zig").canonicalFuture(i.r, path);
        if (eql(u8, canonical, repo)) root_seen = true;
        if (eql(u8, canonical, id) or (forget and eql(u8, name, row.summary))) {
            if (!forget or found or !eql(u8, name, row.summary) or !eql(u8, canonical, id)) return i.r.fail("workspace registration changed", .{});
            found = true;
        }
    }
    if (!root_seen or found != forget) return i.r.fail("cannot verify workspace registration", .{});
    if (forget) {
        _ = try i.command(i.config.tools.jj, &.{ "--ignore-working-copy", "-R", repo, "workspace", "forget", "--", row.summary });
        return;
    }
    if (!eql(u8, try workspaces.pointer(i, id), try i.r.realPath(try i.r.path(&.{ repo, ".jj/repo" })))) return i.r.fail("workspace pointer changed", .{});
    // Only a sibling with a matching .jj/repo pointer absent from the fresh
    // workspace list can have the trash action. Never replace a Trash entry.
    const trash = try i.r.path(&.{ i.r.env.get("HOME") orelse return error.MissingHome, ".Trash" });
    if (!eql(u8, try i.r.realPath(id), id) or !eql(u8, try i.r.realPath(trash), trash)) return i.r.fail("refusing redirected workspace or Trash", .{});
    const cwd = std.Io.Dir.cwd();
    try cwd.renamePreserve(id, cwd, try i.r.path(&.{ trash, std.fs.path.basename(id) }), i.r.io);
}
pub fn run(i: Instance, o: @import("cli.zig").Options, out: *std.Io.Writer) !void {
    const data = try inventory.run(i);
    const rows = try items(i, data);
    if (o.id.len > 0) {
        try act(i, data, rows, o.id, o.kind);
        try std.json.Stringify.value(.{ .status = "ok", .schema = 1, .action = o.kind, .target = o.id }, .{}, out);
    } else if (o.json) {
        try std.json.Stringify.value(.{ .status = "ok", .schema = 1, .items = rows, .tabs = data.tabs, .workspaces = data.workspaces, .errors = data.errors }, .{}, out);
    } else {
        const color = i.r.color;
        try color.write(out, .bold, "Kind\tStatus\tTarget\tSummary");
        try out.writeByte('\n');
        for (rows) |row| try out.print("{s}\t{f}\t{f}\t{s}\n", .{ row.kind, color.paint(.status, row.status), color.paint(.cyan, row.id), row.summary });
        for (data.errors) |msg| try out.print("{f} {s}\n", .{ color.paint(.red, "error:"), msg });
        return;
    }
    try out.writeByte('\n');
}
