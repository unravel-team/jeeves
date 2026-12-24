// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const inventory = @import("inventory.zig");
const workspaces = @import("workspaces.zig");
const host = @import("terminal_host.zig");
const Str = []const u8;
const eql = std.mem.eql;
const vcs = @import("vcs.zig");
const workers = @import("workers.zig");
const Dir = std.Io.Dir;
const Item = struct {
    repository: Str = "",
    session: Str = "",
    program: Str = "",
    reason: Str = "",
    open_beads: usize = 0,
    empty_dir: bool = false,
    id: Str,
    kind: Str,
    path: Str = "",
    status: Str,
    summary: Str,
    safe_actions: []const Str = &.{},
};
fn owned(i: Instance, receipts: []const workers.Receipt, path: Str) !bool {
    // Receipts survive crashes and resume. Only worker stop releases the claim.
    for (receipts) |rec| {
        // The receipt boundary in workers.zig admits only an absolute cwd.
        if (vcs.contained(path, try @import("instance.zig").canonicalFuture(i.r, rec.cwd))) return true;
    }
    return false;
}

fn absent(i: Instance, path: Str) bool {
    _ = Dir.cwd().statFile(i.r.io, path, .{ .follow_symlinks = false }) catch |err| return err == error.FileNotFound;
    return false;
}

fn sibling(i: Instance, tree: Str, repo: Str, path: Str, missing: bool) !bool {
    const parent = std.fs.path.dirname(repo) orelse return false;
    const base = std.fs.path.basename(parent);
    const prefix = try std.mem.concat(i.r.a, u8, &.{ base, "." });
    const leaf = std.fs.path.basename(path);
    if (!vcs.contained(tree, parent) or eql(u8, tree, parent) or !eql(u8, parent, std.fs.path.dirname(path) orelse "") or
        !std.mem.startsWith(u8, leaf, prefix) or leaf.len <= prefix.len or eql(u8, path, repo) or
        !eql(u8, std.fs.path.basename(repo), try std.mem.concat(i.r.a, u8, &.{ prefix, "root" }))) return false;
    for ([_]Str{ repo, if (missing) parent else path, try i.r.path(&.{ repo, ".jj/repo" }) }) |p| {
        const canonical = (try vcs.canonicalDir(i, tree, p)) orelse return false;
        if (!eql(u8, p, canonical)) return false;
    }
    return true;
}

fn actionableFirst(_: void, a: Item, b: Item) bool {
    return a.safe_actions.len > b.safe_actions.len;
}

fn items(i: Instance, data: inventory.Result, seen: workers.Survey) ![]Item {
    var rows: std.array_list.Managed(Item) = .init(i.r.a);
    const clear = !data.incomplete_tabs;
    const tree = try vcs.repositoryTree(i);
    const receipts = seen.records;
    for (data.tabs) |s| {
        if (s.empty) {
            const safe_kill = clear and !eql(u8, s.session_id, (try host.caller(i)).group) and !eql(u8, s.session, i.config.rex.session_label);
            const summary = if (s.session.len > 0) s.session else s.session_id;
            try rows.append(.{
                .kind = "session",
                .id = s.session_id,
                .status = "empty",
                .summary = summary,
                .session = s.session,
                .reason = if (!clear) "incomplete Rex inventory" else if (!safe_kill) "current or manager session" else "",
                .safe_actions = if (safe_kill) &.{"kill-session"} else &.{},
            });
        }
        for (s.windows) |w| {
            const idle = !w.protected and w.blocks.len == 1 and w.blocks[0].idle_shell;
            const busy = for (w.beads) |b| {
                if (!eql(u8, b.status, "closed")) break true;
            } else false;
            const cwd = if (w.blocks.len == 1) w.blocks[0].cwd else "";
            const summary = if (w.label.len > 0) w.label else if (cwd.len > 0) std.fs.path.basename(cwd) else if (s.session.len > 0) s.session else w.window_id;
            try rows.append(.{
                .id = w.window_id,
                .kind = "tab",
                .path = cwd,
                .status = if (w.protected) "protected" else if (idle) "idle" else "busy",
                .summary = summary,
                .session = s.session,
                .program = if (w.blocks.len == 1) w.blocks[0].program else "",
                .reason = if (!clear) "incomplete Rex inventory" else if (busy) "open Bead" else if (!idle) "tab in use" else "",
                .safe_actions = if (clear and idle and !busy) &.{"close-tab"} else &.{},
            });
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
        if (obj.contains("not_a_workspace") and !forgotten) continue;
        const empty = if (obj.get("empty_dir")) |v| v.bool else false;
        const count = obj.get("open_beads").?.array.items.len;
        const exists = obj.get("exists").?.bool;
        const active = path.len > 0 and try owned(i, receipts, path);
        const failed = obj.contains("error") or obj.contains("extras_error") or (!forgotten and (!obj.contains("unlanded_commits") or obj.get("unlanded_commits").? != .array));
        const status: Str = blk: {
            if (!exists) break :blk "missing";
            if (active) break :blk "active";
            if (failed) break :blk "unknown";
            if (!obj.get("clean").?.bool) break :blk "dirty";
            const pending = if (forgotten) obj.get("forgotten_unlanded").?.bool else obj.get("unlanded_commits").?.array.items.len > 0;
            if (pending) break :blk "unlanded";
            break :blk if (forgotten) "forgotten" else "landed";
        };
        const reason: Str = blk: {
            if (name == .string and eql(u8, name.string, "default")) break :blk "default workspace";
            if (path.len == 0) break :blk "unknown workspace path";
            if (active) break :blk "active worker receipt";
            // An unreadable receipt can hold any workspace.
            if (seen.unreadable.len != 0) break :blk try std.fmt.allocPrint(i.r.a, "unreadable worker receipt {s}", .{seen.unreadable[0].receipt});
            if (exists and failed) break :blk "workspace check failed";
            if (eql(u8, status, "dirty")) break :blk "uncommitted edits";
            if (eql(u8, status, "unlanded")) break :blk "unlanded commits";
            if (!clear) break :blk "incomplete Rex inventory";
            if (vcs.contained(path, i.root)) break :blk "Jeeves home";
            if (obj.get("in_use_by_tab").?.bool) break :blk "open Rex tab";
            if (obj.get("kept_by_jeeves_config").?.bool) break :blk "Jeeves configuration";
            if (count > 0) break :blk "open Bead";
            if (!exists) {
                if (!absent(i, path) or !try sibling(i, tree, repo, path, true)) break :blk "cannot verify missing sibling";
                if (name.string.len == 0 or std.mem.indexOfNone(u8, name.string, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.") != null) break :blk "cannot verify workspace name";
                const rev = try std.fmt.allocPrint(i.r.a, "\"{s}\"@", .{name.string});
                const pending = workspaces.unlanded(i, repo, rev) catch break :blk "cannot verify workspace commits";
                if (pending.len != 0) break :blk "unlanded commits";
                break :blk "";
            }
            if (!try sibling(i, tree, repo, path, false) or (!empty and !eql(u8, try workspaces.pointer(i, path), try i.r.path(&.{ repo, ".jj/repo" })))) break :blk "not a verified sibling workspace";
            break :blk "";
        };
        try rows.append(.{
            .id = if (path.len > 0) path else try std.mem.concat(i.r.a, u8, &.{ repo, ":", name.string }),
            .kind = "workspace",
            .path = path,
            .repository = repo,
            .summary = if (name == .string) name.string else std.fs.path.basename(path),
            .status = status,
            .reason = reason,
            .empty_dir = empty,
            .open_beads = count,
            .safe_actions = if (reason.len != 0) &.{} else if (exists) &.{"trash-workspace"} else &.{"forget-workspace"},
        });
    }
    std.mem.sort(Item, rows.items, {}, actionableFirst);
    return rows.items;
}
fn act(i: Instance, data: inventory.Result, rows: []Item, id: Str, kind: Str, expected: Str, destination: *Str, forgot: *bool) !void {
    var target: ?Item = null;
    for (rows) |row| if (eql(u8, row.id, id)) {
        if (target != null) return i.r.fail("ambiguous target", .{});
        target = row;
    };
    const row = target orelse return i.r.fail("target not found", .{});
    if (row.safe_actions.len != 1 or !eql(u8, row.safe_actions[0], kind)) return i.r.fail("action not safe for this target: {s}", .{row.reason});
    if (expected.len > 0 and !eql(u8, expected, row.status)) return i.r.fail("workspace status changed; refresh", .{});
    if (eql(u8, kind, "kill-session")) return (try host.mutation(i)).killEmpty(id);
    if (eql(u8, kind, "close-tab")) {
        for (data.tabs) |s| for (s.windows) |win| {
            if (!eql(u8, win.window_id, id)) continue;
            const terminal = try host.mutation(i);
            const b = win.blocks[0];
            const pane = try terminal.guard(s.session_id, id, b.block_id, win.label);
            const p = (try terminal.foreground(s.session_id, pane)).foreground;
            if (p.pid <= 1 or !eql(u8, p.cwd, b.cwd) or !eql(u8, std.fs.path.basename(if (p.argv0.len > 0) p.argv0 else p.name), b.program)) return i.r.fail("tab foreground changed", .{});
            if (eql(u8, (try terminal.snapshot(s.session_id)).active_window_id orelse "", id)) return i.r.fail("tab is now active", .{});
            return terminal.closeTab(s.session_id, id, b.block_id, win.label);
        };
        unreachable;
    }
    // Hold the launch lock so that no worker can claim the workspace during the action.
    const held = try @import("util").files.lock(i.r, try i.r.path(&.{ i.base_state, "workers.lock" }), true);
    defer held.close(i.r.io);
    const repo = row.repository;
    const forget = eql(u8, row.status, "landed");
    const tree = try vcs.repositoryTree(i);
    if (eql(u8, kind, "forget-workspace")) {
        try registration(i, row, true);
        if (try owned(i, try workers.inventory(i), id) or !absent(i, id)) return i.r.fail("workspace no longer missing or in use", .{});
        return forgetRegistered(i, row, forgot);
    }
    if (!try sibling(i, tree, repo, id, false)) return i.r.fail("not a canonical sibling workspace", .{});
    const cwd = Dir.cwd();
    const before = cwd.statFile(i.r.io, id, .{ .follow_symlinks = false }) catch |err| return i.r.failPath("inspect", id, err);
    const home = try i.r.realPath(i.r.env.get("HOME") orelse return error.MissingHome);
    const trash = try i.r.path(&.{ home, ".Trash" });
    cwd.createDir(i.r.io, trash, .fromMode(0o700)) catch |err| if (err != error.PathAlreadyExists) return i.r.failPath("create Trash", trash, err);
    // macOS lets only a process with Full Disk Access open ~/.Trash for reading.
    // A move into it needs no such access. Reach the Trash through the home directory.
    const bin = cwd.statFile(i.r.io, trash, .{ .follow_symlinks = false }) catch |err| return i.r.failPath("inspect Trash", trash, err);
    if (bin.kind != .directory) return i.r.fail("Trash is not a directory: {s}", .{trash});
    var dest = cwd.openDir(i.r.io, home, .{ .follow_symlinks = false }) catch |err| return i.r.failPath("open", home, err);
    defer dest.close(i.r.io);
    const parent_path = std.fs.path.dirname(id).?;
    var parent = cwd.openDir(i.r.io, parent_path, .{ .follow_symlinks = false }) catch |err| return i.r.failPath("open", parent_path, err);
    defer parent.close(i.r.io);
    const leaf = std.fs.path.basename(id);
    if (forget) try workspaces.checkRegistered(i, id) else if (!row.empty_dir) switch (try workspaces.forgottenState(i, repo, id)) {
        .clean => {},
        .dirty => return i.r.fail("uncommitted edits", .{}),
        .unlanded => return i.r.fail("unlanded commits", .{}),
    };
    try registration(i, row, forget);
    try verify(i, row, tree, before);
    if (forget) {
        try forgetRegistered(i, row, forgot);
        try verify(i, row, tree, before);
    }
    for (0..1000) |n| {
        const name = if (n == 0) leaf else try std.fmt.allocPrint(i.r.a, "{s}-{d}", .{ leaf, n });
        const to = try i.r.path(&.{ trash, name });
        parent.renamePreserve(leaf, dest, try std.fs.path.join(i.r.a, &.{ ".Trash", name }), i.r.io) catch |err| switch (err) {
            error.PathAlreadyExists => continue,
            else => {
                const known = @import("errors.zig").reason(err);
                const why = if (eql(u8, known, "operation failed")) @errorName(err) else known;
                return i.r.fail("cannot move {s} to {s} ({s}); folder left in place, jj forget ran: {}", .{ id, trash, why, forgot.* });
            },
        };
        destination.* = to;
        return;
    }
    return i.r.fail("no available name in Trash; folder left in place", .{});
}

fn forgetRegistered(i: Instance, row: Item, forgot: *bool) !void {
    if (eql(u8, row.summary, "default")) return i.r.fail("default workspace is protected", .{});
    _ = try i.command(i.config.tools.jj, &.{ "--no-pager", "--ignore-working-copy", "-R", row.repository, "workspace", "forget", "--", row.summary });
    forgot.* = true;
    try registration(i, row, false);
}

fn verify(i: Instance, row: Item, tree: Str, before: std.Io.File.Stat) !void {
    const id = row.path;
    const now = try Dir.cwd().statFile(i.r.io, id, .{ .follow_symlinks = false });
    if (now.kind != .directory or before.inode != now.inode or !try sibling(i, tree, row.repository, id, false)) return i.r.fail("workspace path changed", .{});
    if (row.empty_dir) {
        if ((try vcs.directories(i, id)).len != 0) return i.r.fail("folder is no longer empty", .{});
    } else if (!eql(u8, try workspaces.pointer(i, id), try i.r.path(&.{ row.repository, ".jj/repo" }))) return i.r.fail("workspace pointer changed", .{});
    if (try owned(i, try workers.inventory(i), id)) return i.r.fail("active worker receipt", .{});
}

fn registration(i: Instance, row: Item, forget: bool) !void {
    const id = row.path;
    const repo = row.repository;
    const listing = try workspaces.workspaceList(i, repo);
    var lines = std.mem.tokenizeScalar(u8, listing, '\n');
    var found = false;
    var root_seen = false;
    while (lines.next()) |line| {
        const sep = std.mem.indexOfScalar(u8, line, '\t') orelse return error.InvalidWorkspaceList;
        const name = line[0..sep];
        const path = if (line.len == sep + 1) try workspaces.missingRoot(i, repo, name) else line[sep + 1 ..];
        if (!std.fs.path.isAbsolute(path) or std.mem.indexOfScalar(u8, path, '\t') != null) return i.r.fail("cannot verify workspace paths", .{});
        const canonical = try @import("instance.zig").canonicalFuture(i.r, path);
        if (eql(u8, canonical, repo)) root_seen = true;
        if (eql(u8, canonical, id) or (forget and eql(u8, name, row.summary))) {
            if (!forget or found or !eql(u8, name, row.summary) or !eql(u8, canonical, id)) return i.r.fail("workspace registration changed", .{});
            found = true;
        }
    }
    if (!root_seen or found != forget) return i.r.fail("cannot verify workspace registration", .{});
}
pub fn run(i: Instance, o: @import("cli.zig").Options, out: *std.Io.Writer) !void {
    const scope: inventory.Scope = if (o.id.len == 0) .all else if (eql(u8, o.kind, "kill-session")) .{ .session = o.id } else if (eql(u8, o.kind, "close-tab")) .{ .tab = o.id } else .{ .workspace = o.id };
    const data = try inventory.run(i, scope);
    const seen = try workers.survey(i);
    const rows = try items(i, data, seen);
    var errors: std.array_list.Managed(Str) = .init(i.r.a);
    try errors.appendSlice(data.errors);
    for (seen.unreadable) |bad| try errors.append(try std.fmt.allocPrint(i.r.a, "worker receipt {s} is {s}; workspace ownership is unknown", .{ bad.receipt, bad.reason }));
    if (o.id.len > 0) {
        var destination: Str = "";
        var forgot = false;
        try act(i, data, rows, o.id, o.kind, o.expected_status, &destination, &forgot);
        if (o.json) {
            try std.json.Stringify.value(.{ .status = "ok", .schema = 1, .action = o.kind, .target = o.id, .forgot = forgot, .destination = destination }, .{}, out);
        } else if (destination.len > 0) {
            try out.print("Moved {s} to {s} (jj workspace forget: {})", .{ o.id, destination, forgot });
        } else try out.print("{s}: {s}", .{ o.kind, o.id });
    } else if (o.json) {
        try std.json.Stringify.value(.{ .status = "ok", .schema = 1, .items = rows, .tabs = data.tabs, .workspaces = data.workspaces, .errors = errors.items }, .{}, out);
    } else {
        const color = i.r.color;
        try color.write(out, .bold, "Kind\tStatus\tTarget\tSummary");
        try out.writeByte('\n');
        for (rows) |row| try out.print("{s}\t{f}\t{f}\t{s}\n", .{ row.kind, color.paint(.status, row.status), color.paint(.cyan, row.id), row.summary });
        for (errors.items) |msg| try out.print("{f} {s}\n", .{ color.paint(.red, "error:"), msg });
        return;
    }
    try out.writeByte('\n');
}
