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
fn herdrOrigin(s: []const u8) bool {
    const prefix = "From herdr_";
    if (!std.mem.startsWith(u8, s, prefix)) return false;
    var at = prefix.len;
    while (at < s.len and ((s[at] >= 'a' and s[at] <= 'z') or s[at] == '_')) : (at += 1) {}
    return at > prefix.len and std.mem.startsWith(u8, s[at..], ": ");
}
pub fn references(i: Instance, all: []Issue, needles: []const []const u8, open_only: bool, strip_source: bool) ![]Issue {
    var result: std.array_list.Managed(Issue) = .init(i.r.a);
    for (all) |item| {
        if (open_only and std.mem.eql(u8, item.status, "closed")) continue;
        var text = item.text;
        if (strip_source) {
            var b: std.Io.Writer.Allocating = .init(i.r.a);
            var p: usize = 0;
            while (p < text.len) {
                if (std.mem.startsWith(u8, text[p..], "From rex_session: ") or std.mem.startsWith(u8, text[p..], "From rex_block: ") or herdrOrigin(text[p..])) {
                    while (p < text.len and text[p] != '\\' and text[p] != '"' and text[p] != '\r' and text[p] != '\n') : (p += 1) {}
                } else {
                    try b.writer.writeByte(text[p]);
                    p += 1;
                }
            }
            text = b.written();
        }
        for (needles) |n| if ((!strip_source or n.len > 8) and std.mem.indexOf(u8, text, n) != null) {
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
pub const Result = struct { tabs: []Session, workspaces: []std.json.Value, errors: [][]const u8 };
pub fn hostTabs(i: Instance, terminal: host.Host, all: []Issue, errors: *std.array_list.Managed([]const u8)) ![]Session {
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
    const current = blk: {
        const guard = i.r.guardDiagnostic();
        defer guard.deinit();
        break :blk terminal.current() catch host.Location{};
    };
    const worker_receipts = @import("workers.zig").loadAll(i) catch &.{};
    for (listing) |s| {
        const detail = terminal.snapshot(s.session_id) catch |err| {
            try errors.append(vcs.errorText(i, err));
            continue;
        };
        var windows: std.array_list.Managed(Window) = .init(i.r.a);
        for (detail.windows) |w| {
            var blocks: std.array_list.Managed(Block) = .init(i.r.a);
            var needles: std.array_list.Managed([]const u8) = .init(i.r.a);
            const qualified = std.mem.startsWith(u8, s.session_id, "herdr:");
            try needles.append(if (qualified) try std.mem.concat(i.r.a, u8, &.{ s.session_id, "/", w.window_id }) else w.window_id);
            var protected = std.mem.eql(u8, w.label, i.main_manager_tab) or std.mem.eql(u8, w.label, "Jeeves watchdog") or std.mem.startsWith(u8, w.label, i.config.rex.deputy_tab_prefix);
            for (worker_receipts) |wr| {
                if (std.mem.eql(u8, wr.session_id, s.session_id) and std.mem.eql(u8, wr.window_id, w.window_id) and wr.task_id.len > 0) {
                    try needles.append(wr.task_id);
                }
            }
            for (w.layers) |layer| for (layer.blocks) |b| {
                const probe = b.classify(terminal);
                const own = (std.mem.eql(u8, current.group, s.session_id) or (std.mem.eql(u8, current.terminal.backend, "rex") and current.group.len == 0)) and std.mem.eql(u8, current.pane, b.block_id);
                protected = protected or own or probe != .terminal or (terminal.socket == null and blocks.items.len != 0);
                try needles.append(if (qualified) try std.mem.concat(i.r.a, u8, &.{ s.session_id, "/", b.block_id }) else b.block_id);
                var message: []const u8 = "";
                const p = if (probe != .terminal) host.Snapshot{} else terminal.foreground(s.session_id, b) catch |err| blk: {
                    message = vcs.errorText(i, err);
                    try errors.append(message);
                    break :blk host.Snapshot{};
                };
                const title = if (probe != .terminal or message.len != 0) b.label else terminal.title(s.session_id, b) catch |err| blk: {
                    message = vcs.errorText(i, err);
                    try errors.append(message);
                    break :blk "";
                };
                const program = std.fs.path.basename(if (p.foreground.argv0.len > 0) p.foreground.argv0 else p.foreground.name);
                var args: []const u8 = "";
                if (message.len == 0 and p.foreground.pid > 0) {
                    args = i.command("ps", &.{ "-o", "args=", "-p", try std.fmt.allocPrint(i.r.a, "{d}", .{p.foreground.pid}) }) catch |err| blk: {
                        _ = vcs.errorText(i, err);
                        break :blk "";
                    };
                    args = std.mem.trim(u8, args, " \t\r\n");
                    args = args[0..@min(300, args.len)];
                }
                if (message.len != 0) protected = true;
                // The inventory's idle hint is narrower than lifecycle shell detection.
                const idle = if (@import("detection.zig").shellProgram(program)) |shell| switch (shell) {
                    .sh => std.mem.eql(u8, program, "sh"),
                    .bash, .fish, .zsh => !std.mem.startsWith(u8, program, "--"),
                    else => false,
                } else std.mem.eql(u8, program, "login");
                try blocks.append(.{ .creator_name = b.creator_name, .flavor = b.flavor, .host_id = b.host_id, .availability = b.availability, .probe = if (message.len != 0) .failed else probe, .block_id = b.block_id, .own = own, .program = program, .idle_shell = message.len == 0 and idle, .cwd = if (message.len == 0) p.foreground.cwd else "", .args = args, .title = title, .@"error" = message });
            };
            try windows.append(.{ .label = w.label, .window_id = w.window_id, .blocks = blocks.items, .beads = try references(i, all, needles.items, false, true), .protected = protected });
        }
        try result.append(.{ .session = s.label, .session_id = s.session_id, .windows = windows.items, .empty = detail.windows.len == 0 });
    }
    return result.items;
}
pub fn run(i: Instance) !Result {
    const tree = try vcs.repositoryTree(i);
    const all = try issues(i);
    var errors: std.array_list.Managed([]const u8) = .init(i.r.a);
    const ts = try @import("terminal_inventory.zig").tabs(i, all, &errors);
    var cwds: std.array_list.Managed([]const u8) = .init(i.r.a);
    for (ts) |s| for (s.windows) |w| for (w.blocks) |b| {
        if (b.cwd.len > 0) try cwds.append(try @import("instance.zig").canonicalFuture(i.r, b.cwd));
    };
    const workspaces = try @import("workspaces.zig").run(i, tree, all, cwds.items, &errors);
    return .{ .tabs = ts, .workspaces = workspaces, .errors = errors.items };
}
