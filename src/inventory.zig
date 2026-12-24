// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const vcs = @import("vcs.zig");
const host = @import("terminal_host.zig");
pub const Issue = struct {
    id: []const u8 = "",
    status: []const u8 = "",
    labels: ?[][]const u8 = null,
    assignee: []const u8 = "",
    title: []const u8 = "",
    description: []const u8 = "",
    text: []const u8 = "",
    pub fn jsonStringify(v: Issue, j: *std.json.Stringify) !void {
        try j.beginObject();
        inline for (.{ "id", "status", "labels", "assignee", "title" }) |field| {
            try j.objectField(field);
            try j.write(@field(v, field));
        }
        if (v.description.len > 0) {
            try j.objectField("description");
            try j.write(v.description);
        }
        try j.endObject();
    }
};
pub fn issues(i: Instance) ![]Issue {
    const bytes = try i.r.readRequired(try i.r.path(&.{ i.root, ".beads/issues.jsonl" }));
    var result: std.array_list.Managed(Issue) = .init(i.r.a);
    var it = std.mem.splitScalar(u8, bytes, '\n');
    while (it.next()) |line| {
        if (line.len > 16 * 1024 * 1024) return i.r.fail("Beads record exceeds 16 MiB limit", .{});
        var item = i.r.json(Issue, line) catch continue;
        item.text = line;
        try result.append(item);
    }
    return result.items;
}
/// Issue text without the pane IDs that an intake records about its own source.
/// Those IDs name where a request came from, not what the task still uses.
pub fn withoutSource(i: Instance, all: []Issue) ![][]const u8 {
    const texts = try i.r.a.alloc([]const u8, all.len);
    for (all, texts) |item, *dest| {
        const text = item.text;
        dest.* = text;
        if (std.mem.indexOf(u8, text, "From rex_") == null) continue;
        var b: std.Io.Writer.Allocating = .init(i.r.a);
        var p: usize = 0;
        while (p < text.len) {
            if (std.mem.startsWith(u8, text[p..], "From rex_session: ") or std.mem.startsWith(u8, text[p..], "From rex_block: ")) {
                while (p < text.len and text[p] != '\\' and text[p] != '"' and text[p] != '\r' and text[p] != '\n') : (p += 1) {}
            } else {
                try b.writer.writeByte(text[p]);
                p += 1;
            }
        }
        dest.* = b.written();
    }
    return texts;
}
/// `stripped` holds withoutSource for every issue. Short needles match too much there.
pub fn references(i: Instance, all: []Issue, stripped: ?[]const []const u8, needles: []const []const u8, open_only: bool) ![]Issue {
    var result: std.array_list.Managed(Issue) = .init(i.r.a);
    for (all, 0..) |item, n| {
        if (open_only and std.mem.eql(u8, item.status, "closed")) continue;
        const text = if (stripped) |texts| texts[n] else item.text;
        for (needles) |needle| if ((stripped == null or needle.len > 8) and std.mem.indexOf(u8, text, needle) != null) {
            var row = item;
            row.description = "";
            try result.append(row);
            break;
        };
    }
    return result.items;
}
pub const Block = struct { creator_name: []const u8, flavor: []const u8, host_id: []const u8, availability: ?host.Availability, probe: host.Probe, block_id: []const u8, own: bool, program: []const u8, idle_shell: bool, cwd: []const u8, args: []const u8, title: []const u8, @"error": []const u8 };
pub const Window = struct { label: []const u8, window_id: []const u8, blocks: []Block, beads: []Issue, protected: bool };
pub const Session = struct { session: []const u8, session_id: []const u8, windows: []Window, empty: bool };
pub const Result = struct { incomplete_tabs: bool, tabs: []Session, workspaces: []std.json.Value, errors: [][]const u8 };
pub const Scope = union(enum) { all, session: []const u8, tab: []const u8, workspace: []const u8 };

const Pane = struct { terminal: host.Host, session_id: []const u8, block: host.Pane };
const Probed = struct { snapshot: host.Snapshot = .{}, title: []const u8 = "", args: []const u8 = "", @"error": []const u8 = "", errors: [][]const u8 = &.{} };
/// One terminal pane: its foreground process, its title and the process arguments.
fn pane(i: Instance, in: Pane) !Probed {
    var errors: std.array_list.Managed([]const u8) = .init(i.r.a);
    var out: Probed = .{};
    // This task's Instance holds its own diagnostic.
    var terminal = in.terminal;
    terminal.i = i;
    out.snapshot = terminal.foreground(in.session_id, in.block) catch |err| blk: {
        out.@"error" = vcs.errorText(i, err);
        try errors.append(out.@"error");
        break :blk host.Snapshot{};
    };
    out.title = in.block.label;
    if (out.@"error".len == 0) out.title = terminal.title(in.session_id, in.block) catch |err| blk: {
        out.@"error" = vcs.errorText(i, err);
        try errors.append(out.@"error");
        break :blk "";
    };
    if (out.@"error".len == 0 and out.snapshot.foreground.pid > 0) {
        const args = i.command("ps", &.{ "-o", "args=", "-p", try std.fmt.allocPrint(i.r.a, "{d}", .{out.snapshot.foreground.pid}) }) catch |err| blk: {
            _ = vcs.errorText(i, err);
            break :blk "";
        };
        out.args = std.mem.trim(u8, args, " \t\r\n");
        out.args = out.args[0..@min(300, out.args.len)];
    }
    out.errors = errors.items;
    return out;
}
const Group = struct { terminal: host.Host, scope: Scope, session_id: []const u8 };
const Viewed = struct { detail: ?host.Session = null, empty: ?bool = null, errors: [][]const u8 = &.{} };
/// One session: its windows, and whether a session with no window holds no block.
fn group(i: Instance, in: Group) !Viewed {
    var errors: std.array_list.Managed([]const u8) = .init(i.r.a);
    var terminal = in.terminal;
    terminal.i = i;
    const detail = terminal.snapshot(in.session_id) catch |err| {
        try errors.append(vcs.errorText(i, err));
        return .{ .errors = errors.items };
    };
    if (detail.windows.len != 0 or in.scope == .tab) return .{ .detail = detail, .empty = false };
    const listed = terminal.listedBlocks(in.session_id) catch |err| {
        try errors.append(vcs.errorText(i, err));
        return .{ .detail = detail, .errors = errors.items };
    };
    return .{ .detail = detail, .empty = listed.count() == 0 };
}
fn tabs(i: Instance, scope: Scope, all: []Issue, errors: *std.array_list.Managed([]const u8)) ![]Session {
    const map = @import("parallel.zig").map;
    const terminal = host.read(i) catch |err| {
        try errors.append(vcs.errorText(i, err));
        return &.{};
    };
    var result: std.array_list.Managed(Session) = .init(i.r.a);
    const listing = terminal.groups() catch |err| {
        try errors.append(vcs.errorText(i, err));
        return result.items;
    };
    std.mem.sort(host.Session, listing, {}, struct {
        fn less(_: void, a: host.Session, b: host.Session) bool {
            return vcs.less({}, a.session_id, b.session_id);
        }
    }.less);
    const current = terminal.current();
    const worker_receipts = try @import("workers.zig").loadAll(i);
    // Strip once. The ledger can hold megabytes, and every tab searches it.
    const stripped = try withoutSource(i, all);
    // Rex answers each call in about 10 ms. Read the sessions together, then the panes together.
    var groups: std.array_list.Managed(Group) = .init(i.r.a);
    for (listing) |s| {
        if (scope == .session and !std.mem.eql(u8, scope.session, s.session_id)) continue;
        try groups.append(.{ .terminal = terminal, .scope = scope, .session_id = s.session_id });
    }
    const views = try map(i, Group, Viewed, groups.items, group);
    var panes: std.array_list.Managed(Pane) = .init(i.r.a);
    for (groups.items, views) |g, view| {
        const detail = view.detail orelse continue;
        if (scope == .session and detail.windows.len != 0) continue;
        for (detail.windows) |w| {
            if (scope == .tab and !std.mem.eql(u8, scope.tab, w.window_id)) continue;
            for (w.layers) |layer| for (layer.blocks) |b| {
                if (b.classify(terminal) == .terminal) try panes.append(.{ .terminal = terminal, .session_id = g.session_id, .block = b });
            };
        }
    }
    const probes = try map(i, Pane, Probed, panes.items, pane);
    var next: usize = 0;
    var at: usize = 0;
    for (listing) |s| {
        if (scope == .session and !std.mem.eql(u8, scope.session, s.session_id)) continue;
        const view = views[at];
        at += 1;
        const detail = view.detail orelse {
            try errors.appendSlice(view.errors);
            continue;
        };
        if (scope == .session and detail.windows.len != 0) continue;
        var windows: std.array_list.Managed(Window) = .init(i.r.a);
        for (detail.windows) |w| {
            if (scope == .tab and !std.mem.eql(u8, scope.tab, w.window_id)) continue;
            var blocks: std.array_list.Managed(Block) = .init(i.r.a);
            var needles: std.array_list.Managed([]const u8) = .init(i.r.a);
            try needles.append(w.window_id);
            var protected = std.mem.eql(u8, detail.active_window_id orelse "", w.window_id) or std.mem.eql(u8, w.label, i.main_manager_tab) or std.mem.eql(u8, w.label, "Jeeves watchdog") or std.mem.startsWith(u8, w.label, i.config.rex.deputy_tab_prefix);
            for (worker_receipts) |wr| {
                if (std.mem.eql(u8, wr.session_id, s.session_id) and std.mem.eql(u8, wr.window_id, w.window_id) and wr.task_id.len > 0) {
                    try needles.append(wr.task_id);
                }
            }
            for (w.layers) |layer| for (layer.blocks) |b| {
                const probe = b.classify(terminal);
                const own = (std.mem.eql(u8, current.group, s.session_id) or current.group.len == 0) and std.mem.eql(u8, current.pane, b.block_id);
                protected = protected or own or probe != .terminal or blocks.items.len != 0;
                try needles.append(b.block_id);
                var seen: Probed = .{ .title = b.label };
                if (probe == .terminal) {
                    seen = probes[next];
                    next += 1;
                }
                try errors.appendSlice(seen.errors);
                const p = seen.snapshot;
                const message = seen.@"error";
                const program = std.fs.path.basename(if (p.foreground.argv0.len > 0) p.foreground.argv0 else p.foreground.name);
                if (message.len != 0 or p.foreground.pid <= 1) protected = true;
                // The inventory's idle hint is narrower than lifecycle shell detection.
                const idle = if (@import("detection.zig").shellProgram(program)) |shell| switch (shell) {
                    .sh => std.mem.eql(u8, program, "sh"),
                    .bash, .fish, .zsh => !std.mem.startsWith(u8, program, "--"),
                    else => false,
                } else std.mem.eql(u8, program, "login");
                try blocks.append(.{ .creator_name = b.creator_name, .flavor = b.flavor, .host_id = b.host_id, .availability = b.availability, .probe = if (message.len != 0) .failed else probe, .block_id = b.block_id, .own = own, .program = program, .idle_shell = message.len == 0 and idle, .cwd = if (message.len == 0) p.foreground.cwd else "", .args = seen.args, .title = seen.title, .@"error" = message });
            };
            try windows.append(.{ .label = w.label, .window_id = w.window_id, .blocks = blocks.items, .beads = try references(i, all, stripped, needles.items, false), .protected = protected });
        }
        if (scope == .tab and windows.items.len == 0) continue;
        try errors.appendSlice(view.errors);
        try result.append(.{ .session = s.label, .session_id = s.session_id, .windows = windows.items, .empty = view.empty orelse continue });
    }
    return result.items;
}
const Half = struct { part: enum { tabs, workspaces }, scope: Scope, tree: []const u8, all: []Issue };
const Seen = struct { tabs: []Session = &.{}, workspaces: []std.json.Value = &.{}, errors: [][]const u8 };
fn half(i: Instance, h: Half) !Seen {
    var errors: std.array_list.Managed([]const u8) = .init(i.r.a);
    if (h.part == .tabs) return .{ .tabs = try tabs(i, h.scope, h.all, &errors), .errors = errors.items };
    const rows = try @import("workspaces.zig").run(i, h.tree, h.all, &errors, if (h.scope == .workspace) h.scope.workspace else null);
    return .{ .workspaces = rows, .errors = errors.items };
}
pub fn run(i: Instance, scope: Scope) !Result {
    const tree = try vcs.repositoryTree(i);
    const all = try issues(i);
    // Terminal safety depends on Rex and Beads, never on workspace status.
    if (scope == .session or scope == .tab) {
        const seen = try half(i, .{ .part = .tabs, .scope = scope, .tree = tree, .all = all });
        return .{ .incomplete_tabs = seen.errors.len != 0, .tabs = seen.tabs, .workspaces = &.{}, .errors = seen.errors };
    }
    // Rex and the repositories do not depend on each other. Read both at once.
    const seen = try @import("parallel.zig").map(i, Half, Seen, &.{
        .{ .part = .tabs, .scope = scope, .tree = tree, .all = all },
        .{ .part = .workspaces, .scope = scope, .tree = tree, .all = all },
    }, half);
    var cwds: std.array_list.Managed([]const u8) = .init(i.r.a);
    for (seen[0].tabs) |s| for (s.windows) |w| for (w.blocks) |b| {
        if (b.cwd.len > 0) try cwds.append(try @import("instance.zig").canonicalFuture(i.r, b.cwd));
    };
    try @import("workspaces.zig").markTabs(i, seen[1].workspaces, cwds.items);
    return .{ .incomplete_tabs = seen[0].errors.len != 0, .tabs = seen[0].tabs, .workspaces = seen[1].workspaces, .errors = try std.mem.concat(i.r.a, []const u8, &.{ seen[0].errors, seen[1].errors }) };
}
