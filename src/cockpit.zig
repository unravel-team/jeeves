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

pub fn open(i: Instance, o: Options, out: *std.Io.Writer) !bool {
    const view = o.view() orelse return false;
    if (o.plain or o.json) return false;
    if (!o.open) {
        if (i.r.env.get("JEEVES_HOST") != null or host.callerPane(i).len == 0 or !(std.Io.File.stdout().isTty(i.r.io) catch false)) return false;
        const guard = i.r.guardDiagnostic();
        defer guard.deinit();
        return (dispatch(i, o, view) catch null) != null;
    }
    // An agent asked for a board. A silent table would hide the failure.
    if (host.callerPane(i).len == 0) return i.r.fail("--open needs a Rex pane: REX_BLOCK is not set; run it inside the Rex session or use --plain", .{});
    const opened = (try dispatch(i, o, view)) orelse return i.r.fail("cannot open the Rex board; run jeeves doctor, repair with jeeves init, or use --plain", .{});
    try out.print("{s} {s}\n", .{ if (opened.reused) "Focused" else "Opened", opened.label });
    return true;
}

// A filtered launch gets its own tab. The title is short and for people: two
// entries can share its eight ID characters. Reuse goes by `identity`.
pub fn title(a: std.mem.Allocator, o: Options) !struct { label: Str, dedicated: bool } {
    const unread = o.command == .unread or (o.command == .projects and (o.task.len != 0 or o.needs_you));
    const tasks = o.command == .tasks;
    const target: Str = if (o.task.len != 0) o.task else if (o.entry.len != 0) try std.mem.concat(a, u8, &.{ if (eql(u8, o.entry_kind, "decisions")) "decision" else if (eql(u8, o.entry_kind, "progress")) "progress" else "entry", " ", o.entry[0..8] }) else "";
    const parts = [_]Str{
        if (tasks and target.len == 0) o.project else "",
        target,
        if (o.needs_you and target.len == 0 and o.project.len != 0) "needs you" else "",
    };
    var dedicated = false;
    for (parts) |part| dedicated = dedicated or ((tasks or unread) and part.len != 0);
    const base: Str = switch (o.command) {
        .projects, .unread => if (o.project.len != 0 and (dedicated or !unread)) o.project else if (unread) "Unread" else "Projects",
        .tasks, .status => "Tasks",
        .@"local-changes" => "Local Changes",
        .housekeeping => "Housekeeping",
        else => unreachable,
    };
    var label: Str = try std.mem.concat(a, u8, &.{ "Jeeves: ", base[0..@min(base.len, 120)] });
    if (dedicated) for (parts) |part| if (part.len != 0) {
        label = try std.mem.concat(a, u8, &.{ label, " · ", part });
    };
    return .{ .label = label, .dedicated = dedicated };
}
test title {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const cases = [_]struct { Options, Str, bool }{
        .{ .{ .command = .unread }, "Jeeves: Unread", false },
        .{ .{ .command = .unread, .needs_you = true }, "Jeeves: Unread", false },
        .{ .{ .command = .unread, .project = "demo" }, "Jeeves: Unread", false },
        .{ .{ .command = .unread, .project = "demo", .needs_you = true }, "Jeeves: demo · needs you", true },
        .{ .{ .command = .unread, .project = "demo", .needs_you = true, .task = "demo-3qm.331" }, "Jeeves: demo · demo-3qm.331", true },
        .{ .{ .command = .unread, .task = "demo-3qm.33" }, "Jeeves: Unread · demo-3qm.33", true },
        .{ .{ .command = .unread, .project = "demo", .entry = "0123456789abcdef" }, "Jeeves: demo · entry 01234567", true },
        .{ .{ .command = .unread, .project = "demo", .entry = "0123456789abcdef", .entry_kind = "progress" }, "Jeeves: demo · progress 01234567", true },
        .{ .{ .command = .unread, .project = "demo", .entry = "0123456789abcdef", .entry_kind = "decisions" }, "Jeeves: demo · decision 01234567", true },
        .{ .{ .command = .unread, .project = "demo", .entry = "fedcba9876543210", .entry_kind = "decisions" }, "Jeeves: demo · decision fedcba98", true },
        .{ .{ .command = .projects }, "Jeeves: Projects", false },
        .{ .{ .command = .projects, .project = "demo" }, "Jeeves: demo", false },
        .{ .{ .command = .projects, .project = "demo", .task = "t-1" }, "Jeeves: demo · t-1", true },
        .{ .{ .command = .tasks }, "Jeeves: Tasks", false },
        .{ .{ .command = .tasks, .needs_you = true }, "Jeeves: Tasks", false },
        .{ .{ .command = .tasks, .task = "demo-pwfw.185" }, "Jeeves: Tasks · demo-pwfw.185", true },
        .{ .{ .command = .tasks, .project = "demo" }, "Jeeves: Tasks · demo", true },
        .{ .{ .command = .tasks, .project = "demo-harness", .needs_you = true }, "Jeeves: Tasks · demo-harness · needs you", true },
        .{ .{ .command = .housekeeping }, "Jeeves: Housekeeping", false },
    };
    for (cases) |case| {
        const got = try title(arena.allocator(), case[0]);
        try t.expectEqualStrings(case[1], got.label);
        try t.expectEqual(case[2], got.dedicated);
    }
}

// The exact target of a filtered launch: command, project, whole task and entry
// IDs and the scope flags. A tab is reused only for an equal identity.
fn identity(a: std.mem.Allocator, command: Str, o: Options, decisions: bool) !Str {
    return std.fmt.allocPrint(a, "{s}|{s}|{s}|{s}|{s}|{s}", .{ command, o.project, o.task, o.entry, if (o.needs_you) "needs-you" else "", if (decisions) "decisions" else "" });
}
test identity {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const one: Options = .{ .command = .unread, .project = "demo", .entry = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" };
    var two = one;
    two.entry = "01234567ffffffffffffffffffffffffffffffffffffffffffffffffffffffff";
    try t.expectEqualStrings((try title(a, one)).label, (try title(a, two)).label);
    try t.expectEqualStrings("unread|demo||0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef||decisions", try identity(a, "unread", one, true));
    try t.expect(!eql(u8, try identity(a, "unread", one, true), try identity(a, "unread", two, true)));
    const task: Options = .{ .command = .unread, .project = "demo", .task = "demo-3qm.331", .needs_you = true };
    try t.expectEqualStrings("unread|demo|demo-3qm.331||needs-you|", try identity(a, "unread", task, false));
    for ([_]Str{ try identity(a, "unread", task, true), try identity(a, "tasks", task, false), try identity(a, "unread", .{ .project = "demo", .task = "demo-3qm.331" }, false), try identity(a, "unread", .{ .project = "demo-int", .task = "demo-3qm.331", .needs_you = true }, false) }) |other| try t.expect(!eql(u8, other, try identity(a, "unread", task, false)));
}

const Opened = struct { label: Str, reused: bool };
fn dispatch(i: Instance, o: Options, view: Str) !?Opened {
    const h = try host.read(i);
    var here = h.current();
    if (here.group.len == 0) here.group = try h.callerSession(here.pane);
    if (here.group.len == 0 or h.host_id.len == 0) return null;
    const Creator = struct { name: Str, host_id: Str, flavors: []struct { flavor: Str } };
    const list = try i.r.json(struct { creators: []Creator }, try h.api("block_creator.list", struct {}{}));
    const connected = outer: for (list.creators) |c| {
        if (!eql(u8, c.name, creator) or !eql(u8, c.host_id, h.host_id)) continue;
        for (c.flavors) |f| if (eql(u8, f.flavor, board)) break :outer true;
    } else false;
    if (!connected) return null;
    const named = try title(i.r.a, o);
    const label = named.label;
    const unread = o.command == .unread or (o.command == .projects and named.dedicated);
    const command: Str = if (unread) "unread" else @tagName(o.command);
    const decisions = o.decisions or (o.command == .projects and unread) or o.entry.len != 0;
    const key = if (named.dedicated) try identity(i.r.a, command, o, decisions) else "";
    const client = i.r.env.get("REX_CLIENT_ID") orelse "";
    const windows = (try h.snapshot(here.group)).windows;
    if (named.dedicated) for (windows) |win| for (win.layers) |layer| for (layer.blocks) |b| {
        if (!eql(u8, b.creator_name, creator) or !eql(u8, b.flavor, board) or !eql(u8, b.host_id, h.host_id) or b.host.len != 0 or b.availability != null) continue;
        const raw = h.api("block.method", .{ .session_id = here.group, .block_id = b.block_id, .method = "summary", .args = struct {}{} }) catch continue;
        const Summary = struct { key: Str = "" };
        const summary = i.r.json(Summary, raw) catch continue;
        if (!eql(u8, summary.key, key)) continue;
        {
            // A refusal here is handled below. It must not become the message of a later error.
            const guard = i.r.guardDiagnostic();
            defer guard.deinit();
            _ = h.api("block.method", .{ .session_id = here.group, .block_id = b.block_id, .method = "show", .args = .{
                .view = view,
                .command = command,
                .project = o.project,
                .decisions = decisions,
                .needs_you = o.needs_you,
                .commits = o.commits,
                .task = o.task,
                .entry = o.entry,
                .target = label,
                .key = key,
            } }) catch {
                // A board refuses while it holds a reply draft. Keep the draft, and reuse
                // the tab only if it still shows this exact target. Otherwise open a new tab.
                const again = h.api("block.method", .{ .session_id = here.group, .block_id = b.block_id, .method = "summary", .args = struct {}{} }) catch continue;
                if (!eql(u8, (i.r.json(Summary, again) catch continue).key, key)) continue;
            };
        }
        if (!o.background) {
            _ = try h.api("session.focus_block", .{ .session_id = here.group, .block_id = b.block_id });
            selectApps(i, h, client, here.group, win.window_id) catch {};
        }
        return .{ .label = label, .reused = true };
    };
    for (windows) |win| {
        const anchor_here = outer: for (win.layers) |layer| {
            for (layer.blocks) |b| if (eql(u8, b.block_id, here.pane) and b.classify(h) == .terminal) break :outer true;
        } else false;
        if (!anchor_here) continue;
        const args = .{
            .source_session_id = here.group,
            .source_window_id = win.window_id,
            .source_block_id = here.pane,
            .client_id = client,
            .session_id = here.group,
            .host_id = h.host_id,
            .view = view,
            .command = command,
            .project = o.project,
            .decisions = decisions,
            .needs_you = o.needs_you,
            .commits = o.commits,
            .task = o.task,
            .entry = o.entry,
            .target = if (named.dedicated) label else "",
            .key = key,
            .dedicated = true,
        };
        const response = try h.api("session.new_window", .{
            .session_id = here.group,
            .window_label = label,
            .focus = !o.background,
            .layout = .{ .block = .{ .flavor = board, .label = label, .options = args } },
        });
        const window = try i.r.json(struct { window_id: Str, block_ids: []Str }, response);
        if (window.block_ids.len != 1 or window.block_ids[0].len == 0) return null;
        if (!o.background) {
            _ = try h.api("session.focus_block", .{ .session_id = here.group, .block_id = window.block_ids[0] });
            // The tab exists even when Remote Control is disabled. Do not
            // fall through to a second, plain rendering on app refusal.
            selectApps(i, h, client, here.group, window.window_id) catch {};
        }
        return .{ .label = label, .reused = false };
    }
    return null;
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
