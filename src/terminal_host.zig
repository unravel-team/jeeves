// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const state = @import("util").files;
const process = @import("process.zig");
const eql = std.mem.eql;
pub const Ownership = struct {
    backend: []const u8 = "",
    server: []const u8 = "",
    pub fn same(a: Ownership, b: Ownership) bool {
        return eql(u8, a.backend, b.backend) and eql(u8, a.server, b.server);
    }
    pub fn display(t: Ownership, i: Instance) ![]const u8 {
        return if (t.server.len == 0) t.backend else std.fmt.allocPrint(i.r.a, "{s} (server {s})", .{ t.backend, t.server });
    }
};
pub const Selection = struct { terminal: Ownership, reason: []const u8 };
const Str = []const u8;
pub const Availability = struct { state: Str = "", reason: Str = "", message: Str = "", retry_at: Str = "" };
pub const Probe = enum { terminal, nonterminal, remote, unavailable, unknown, failed };
pub const Pane = struct {
    block_id: Str,
    creator_name: Str = "",
    flavor: Str = "",
    label: Str = "",
    host: Str = "",
    host_id: Str = "",
    ui: []const Str = &.{},
    availability: ?Availability = null,
    pub fn classify(p: Pane, h: Host) Probe {
        if (p.availability != null) return .unavailable;
        const creator = "com.superlogical.terminal";
        if (p.block_id.len == 0 or p.creator_name.len == 0 or p.flavor.len <= p.creator_name.len + 1 or !std.mem.startsWith(u8, p.flavor, p.creator_name) or p.flavor[p.creator_name.len] != '.') return .unknown;
        if (!eql(u8, p.creator_name, creator)) return if (std.mem.startsWith(u8, p.flavor, creator ++ ".")) .unknown else .nonterminal;
        if (!eql(u8, p.flavor, creator ++ ".shell")) return .unknown;
        if (p.host.len != 0) return .remote;
        if (h.host_id.len == 0 or p.host_id.len == 0) return .unknown;
        return if (eql(u8, p.host_id, h.host_id)) .terminal else .remote;
    }
};
pub const Layer = struct { blocks: []Pane = &.{} };
pub const Window = struct { window_id: []const u8 = "", label: []const u8 = "", layers: []Layer = &.{} };
pub const Session = struct { active_window_id: ?Str = null, session_id: []const u8 = "", label: []const u8 = "", windows: []Window = &.{} };
pub const Location = struct { terminal: Ownership = .{}, group: []const u8 = "", tab: []const u8 = "", pane: []const u8 = "" };
pub const Process = struct { name: []const u8 = "", pid: i32 = 0, argv0: []const u8 = "", cwd: []const u8 = "" };
pub const Snapshot = struct { foreground: Process = .{}, raw: std.json.Value = .null };
pub const Launch = struct { group: []const u8 = "", group_label: []const u8 = "", label: []const u8, cwd: []const u8, argv: []const []const u8 };
pub const Created = struct { location: Location, raw: std.json.Value };
pub fn validateReceipt(i: Instance, owned: Ownership, file: Str) !void {
    if (owned.backend.len != 0 and !eql(u8, owned.backend, "rex"))
        return i.r.fail("unsupported terminal backend in {s}; only Rex is supported. Inspect the receipt before retrying", .{file});
}
fn validateConfig(i: Instance) !void {
    const choice = i.config.terminal.backend;
    if (choice.len != 0 and !eql(u8, choice, "rex")) return i.r.fail("unsupported terminal backend: terminal.backend must be rex", .{});
}
pub fn detect(i: Instance) !Selection {
    try validateConfig(i);
    if (i.config.terminal.backend.len != 0) return .{ .terminal = .{ .backend = "rex" }, .reason = "explicit terminal.backend" };
    const path = try process.lookPath(i.r, i.config.tools.rex);
    std.Io.Dir.cwd().access(i.r.io, path, .{ .execute = true }) catch return i.r.fail("install Rex on the execution host", .{});
    return .{ .terminal = .{ .backend = "rex" }, .reason = "Rex detected" };
}
pub fn selection(i: Instance) !Selection {
    const bytes = (try i.r.read(try i.r.path(&.{ i.base_state, "terminal.json" }))) orelse return detect(i);
    const pinned = try i.r.json(Ownership, bytes);
    try validateReceipt(i, pinned, "terminal.json");
    if (pinned.backend.len == 0 or pinned.server.len == 0) return i.r.fail("invalid terminal ownership; inspect terminal.json", .{});
    try validateConfig(i);
    return .{ .terminal = pinned, .reason = "pinned ownership" };
}
pub fn guide(i: Instance) []const u8 {
    const guard = i.r.guardDiagnostic();
    defer guard.deinit();
    _ = selection(i) catch return "Stop terminal inspection. Run `jeeves doctor` and resolve Rex ownership first.";
    return "Read `rex skill show` for the installed version's offline guide. No setup is needed. Inspect only the recorded session and block. Read process information and bounded screen output. Never type into a pane, change focus or close resources during inspection.";
}
fn rex(i: Instance, comptime T: type, autostart: bool, args: []const []const u8) !T {
    const argv = try std.mem.concat(i.r.a, []const u8, &.{ &.{if (autostart) "--autostart=true" else "--autostart=false"}, args });
    const tool = try process.lookPath(i.r, i.config.tools.rex);
    std.Io.Dir.cwd().access(i.r.io, tool, .{ .execute = true }) catch |err| {
        if (err == error.FileNotFound) return i.r.fail("{s}: executable file not found; inspect before retrying", .{i.config.tools.rex});
        return err;
    };
    const bytes = try i.command(tool, argv);
    if (T == void) return;
    if (T == Str) return bytes;
    return i.r.json(T, bytes) catch |err| return i.r.fail("invalid Rex JSON: {s}", .{@import("errors.zig").reason(err)});
}
fn strict(i: Instance, comptime T: type, bytes: Str) !T {
    // Unlike Runtime.json, do not erase nulls or accept duplicate keys.
    const raw = std.json.parseFromSliceLeaky(std.json.Value, i.r.a, bytes, .{}) catch return i.r.fail("invalid Rex snapshot; inspect the terminal", .{});
    if (T == std.json.Value) return raw;
    return std.json.parseFromValueLeaky(T, i.r.a, raw, .{ .ignore_unknown_fields = true }) catch return i.r.fail("invalid Rex snapshot; inspect the terminal", .{});
}
fn unique(set: *std.StringHashMap(void), id: Str) !void {
    if (std.mem.trim(u8, id, " \r\n\t").len == 0 or (try set.getOrPut(id)).found_existing) return error.InvalidRexIdentity;
}
pub const Host = struct {
    host_id: Str = "",
    i: Instance,
    owned: Ownership,
    pub fn probe(h: Host, allow: bool) ![]const u8 {
        const reply = rex(h.i, struct { endpoint: []const u8 = "" }, allow, &.{ "whoami", "--json" }) catch |err| {
            // Without autostart, the usual cause is that the Rex app is not open. Say so before the tool's own words.
            if (err != error.Reported or allow) return err;
            return h.i.r.fail("Rex is not running or not reachable. Open the Rex app, then run this command again. Detail: {s}", .{h.i.r.diagnostic orelse "no detail"});
        };
        return reply.endpoint;
    }
    pub fn callerSession(h: Host, pane: Str) !Str {
        const here = try rex(h.i, struct { session_id: Str }, false, &.{ "block", "inspect", pane, "--json" });
        return here.session_id;
    }
    pub fn groups(h: Host) ![]Session {
        const Summary = struct { session_id: Str, label: Str = "" };
        const listing = try strict(h.i, struct { sessions: ?[]Summary }, try rex(h.i, Str, false, &.{ "ls", "--json" }));
        const summaries = listing.sessions orelse return &.{};
        const sessions = try h.i.r.a.alloc(Session, summaries.len);
        var ids = std.StringHashMap(void).init(h.i.r.a);
        for (summaries, sessions) |s, *dest| {
            try unique(&ids, s.session_id);
            dest.* = .{ .session_id = s.session_id, .label = s.label };
        }
        return sessions;
    }
    pub fn api(h: Host, method: Str, params: anytype) !Str {
        const body = try std.json.Stringify.valueAlloc(h.i.r.a, params, .{});
        const server = h.owned.server;
        return rex(h.i, Str, false, if (server.len == 0)
            &.{ "api", "call", method, body }
        else
            &.{ "-S", server, "api", "call", method, body });
    }
    pub fn snapshot(h: Host, group: Str) !Session {
        const WireLayer = struct { blocks: ?[]Pane };
        const WireWindow = struct { window_id: Str, label: Str = "", layers: ?[]WireLayer };
        const view = try strict(h.i, struct { revision: std.json.Value, session_id: Str, label: Str = "", active_window_id: ?Str = null, windows: ?[]WireWindow = null }, try h.api("session.view", .{ .session_id = group }));
        if (view.revision != .integer or view.revision.integer < 0) return h.i.r.fail("invalid Rex snapshot; inspect the terminal", .{});
        if (std.mem.trim(u8, group, " \r\n\t").len == 0 or !eql(u8, group, view.session_id)) return error.InvalidRexIdentity;
        var windows = std.StringHashMap(void).init(h.i.r.a);
        var blocks = std.StringHashMap(void).init(h.i.r.a);
        const items = view.windows orelse &.{};
        const result = try h.i.r.a.alloc(Window, items.len);
        for (items, result) |w, *out| {
            try unique(&windows, w.window_id);
            const layers = w.layers orelse &.{};
            out.* = .{ .window_id = w.window_id, .label = w.label, .layers = try h.i.r.a.alloc(Layer, layers.len) };
            for (layers, out.layers) |l, *layer| {
                layer.* = .{ .blocks = l.blocks orelse &.{} };
                for (layer.blocks) |p| try unique(&blocks, p.block_id);
            }
        }
        return .{ .session_id = group, .label = view.label, .active_window_id = view.active_window_id, .windows = result };
    }
    pub fn listedBlocks(h: Host, group: Str) !std.StringHashMap(void) {
        var ids = std.StringHashMap(void).init(h.i.r.a);
        const all = try strict(h.i, struct { session_id: ?Str = null, blocks: ?[]struct { block_id: Str } = null }, try h.api("session.list_blocks", .{ .session_id = group }));
        if (all.session_id) |sid| if (!eql(u8, group, sid)) return error.InvalidRexIdentity;
        for (all.blocks orelse &.{}) |p| try unique(&ids, p.block_id);
        return ids;
    }
    pub fn gone(h: Host, id: Str) !bool {
        if (id.len == 0) return false;
        for (try h.groups()) |g| {
            const s = try h.snapshot(g.session_id);
            for (s.windows) |w| for (w.layers) |l| for (l.blocks) |b| {
                if (eql(u8, b.block_id, id)) return false;
            };
            const ids = try h.listedBlocks(g.session_id);
            if (ids.contains(id)) return false;
        }
        return true;
    }
    pub fn requireSolePane(h: Host, s: Session, tab: Str, id: Str, label: Str) !Pane {
        for (s.windows) |w| if (eql(u8, w.window_id, tab)) {
            var only: ?Pane = null;
            for (w.layers) |layer| for (layer.blocks) |p| {
                if (only != null) return h.i.r.fail("{s} tab contains other panes; refusing unrelated work", .{if (eql(u8, label, h.i.config.rex.manager_tab)) "manager" else "worker"});
                only = p;
            };
            if (only) |p| if (eql(u8, w.label, label) and eql(u8, p.block_id, id) and p.classify(h) == .terminal) return p;
        };
        return h.i.r.fail("terminal tab changed or unavailable; inspect before retrying", .{});
    }
    pub fn guard(h: Host, group: Str, tab: Str, id: Str, label: Str) !Pane {
        return h.requireSolePane(try h.snapshot(group), tab, id, label);
    }
    pub fn current(h: Host) Location {
        return .{ .terminal = h.owned, .group = h.i.r.env.get("REX_SESSION_ID") orelse h.i.r.env.get("REX_SESSION") orelse "", .pane = callerPane(h.i) };
    }
    pub fn foreground(h: Host, group: Str, block: Pane) !Snapshot {
        if (block.classify(h) != .terminal) return h.i.r.fail("cannot inspect possible manager: {s} block", .{@tagName(block.classify(h))});
        const pane = block.block_id;
        const raw = try strict(h.i, std.json.Value, try h.api("com.superlogical.terminal.process", .{ .session_id = group, .block_id = pane }));
        if (raw != .object or !raw.object.contains("foreground")) return h.i.r.fail("invalid Rex process response for {s}", .{pane});
        var p = try h.i.r.json(Snapshot, try std.json.Stringify.valueAlloc(h.i.r.a, raw, .{}));
        if (raw.object.get("foreground").? != .null and (p.foreground.pid <= 0 or (p.foreground.argv0.len == 0 and p.foreground.name.len == 0))) return h.i.r.fail("incomplete Rex process response for {s}", .{pane});
        p.raw = raw;
        return p;
    }
    pub fn title(h: Host, group: Str, block: Pane) ![]const u8 {
        if (block.classify(h) != .terminal) return h.i.r.fail("cannot inspect possible manager: {s} block", .{@tagName(block.classify(h))});
        const pane = block.block_id;
        return (try strict(h.i, struct { title: Str }, try h.api("com.superlogical.terminal.title", .{ .session_id = group, .block_id = pane }))).title;
    }
    pub fn launch(h: Host, spec: Launch) !Created {
        const prefix: []const []const u8 = if (spec.group.len == 0) &.{ "new", spec.group_label, "-c", spec.cwd, "--window", spec.label, "--keep-open", "--json", "--" } else &.{ "window", "new", "-s", spec.group, spec.label, "-c", spec.cwd, "--focus=false", "--keep-open", "--json", "--" };
        const raw = try rex(h.i, std.json.Value, false, try std.mem.concat(h.i.r.a, []const u8, &.{ prefix, spec.argv }));
        const Tab = struct { window_id: []const u8 = "", block_ids: []const []const u8 = &.{} };
        const Response = struct { session_id: []const u8 = "", window_id: []const u8 = "", block_ids: []const []const u8 = &.{}, initial_windows: []const Tab = &.{} };
        const c = try h.i.r.json(Response, try std.json.Stringify.valueAlloc(h.i.r.a, raw, .{}));
        const new = spec.group.len == 0;
        if (new and (c.session_id.len == 0 or c.initial_windows.len != 1)) return h.ambiguous();
        const group = if (new) c.session_id else spec.group;
        if (!new and c.session_id.len != 0 and !eql(u8, c.session_id, group)) return h.ambiguous();
        const blocks = if (new) c.initial_windows[0].block_ids else c.block_ids;
        if (blocks.len != 1 or blocks[0].len == 0) return h.ambiguous();
        var tab = c.window_id;
        if (new) {
            tab = "";
            const session = try h.snapshot(group);
            if (session.session_id.len != 0 and !eql(u8, session.session_id, group)) return h.ambiguous();
            for (session.windows) |w| for (w.layers) |layer| for (layer.blocks) |b| {
                if (eql(u8, b.block_id, blocks[0])) {
                    if (tab.len != 0 or w.window_id.len == 0) return h.ambiguous();
                    tab = w.window_id;
                }
            };
            const reported = c.initial_windows[0].window_id;
            if (reported.len != 0 and !eql(u8, reported, tab)) return h.ambiguous();
        }
        if (tab.len == 0) return h.ambiguous();
        // rex new and window new label the tab only. A cosmetic failure
        // must not lose the receipt for a process already running.
        const diagnostic = h.i.r.guardDiagnostic();
        defer diagnostic.deinit();
        _ = h.api("session.set_block_label", .{ .session_id = group, .block_id = blocks[0], .label = spec.label }) catch {};
        return .{ .location = .{ .terminal = h.owned, .group = group, .tab = tab, .pane = blocks[0] }, .raw = raw };
    }
    fn ambiguous(h: Host) error{ Reported, OutOfMemory } {
        return h.i.r.fail("terminal host created an ambiguous location; inspect before retrying", .{});
    }
    pub fn killEmpty(h: Host, id: Str) !void {
        if (eql(u8, id, h.current().group) or (try h.snapshot(id)).windows.len != 0 or (try h.listedBlocks(id)).count() != 0) return h.i.r.fail("session is in use", .{});
        try rex(h.i, void, false, &.{ "-S", h.owned.server, "kill", "--", id });
    }
    pub fn closeTab(h: Host, group: []const u8, tab: Str, pane: Str, label: Str) !void {
        _ = try h.guard(group, tab, pane, label);
        _ = try h.api("block.close", .{ .session_id = group, .block_id = pane });
        for (try h.groups()) |g| if (eql(u8, group, g.session_id)) {
            for ((try h.snapshot(group)).windows) |w| if (eql(u8, w.window_id, tab)) return h.i.r.fail("tab changed during close; inspect remaining blocks", .{});
        };
        if (!try h.gone(pane)) return h.i.r.fail("block still present after close", .{});
    }
};
pub fn access(i: Instance, mutate: bool, allow_start: bool) !Host {
    return accessSelected(i, (try selection(i)).terminal, mutate, allow_start);
}
pub fn accessSelected(i: Instance, owned: Ownership, mutate: bool, allow_start: bool) !Host {
    var h: Host = .{ .i = i, .owned = owned };
    try validateReceipt(i, owned, "terminal ownership");
    const server = try h.probe(allow_start);
    if (!std.mem.startsWith(u8, server, "unix://")) return i.r.fail("terminal operations require a local {s} server", .{owned.backend});
    if (owned.server.len != 0 and !eql(u8, owned.server, server)) return i.r.fail("terminal server differs from pinned ownership; inspect before retrying", .{});
    h.host_id = (try strict(i, struct { host_id: Str }, try h.api("server.status", struct {}{}))).host_id;
    if (mutate) {
        const held = try state.lock(i.r, try i.r.path(&.{ i.base_state, "terminal.lock" }), true);
        defer held.close(i.r.io);
        const current_ = (try selection(i)).terminal;
        if (!eql(u8, current_.backend, owned.backend) or (current_.server.len != 0 and !eql(u8, current_.server, server))) return i.r.fail("terminal ownership changed; inspect before retrying", .{});
        h.owned.server = server;
        try state.atomicJSON(i.r, try i.r.path(&.{ i.base_state, "terminal.json" }), h.owned);
    }
    return h;
}
/// The pane that the calling process runs in, from the terminal host's environment.
pub fn callerPane(i: Instance) []const u8 {
    return i.r.env.get("REX_BLOCK_ID") orelse i.r.env.get("REX_BLOCK") orelse "";
}
pub fn caller(i: Instance) !Location {
    const selected = (try selection(i)).terminal;
    return (Host{ .i = i, .owned = selected }).current();
}
pub fn read(i: Instance) !Host {
    return access(i, false, false);
}
pub fn mutation(i: Instance) !Host {
    return access(i, true, false);
}
pub fn probe(i: Instance, allow: bool) ![]const u8 {
    const h = try access(i, allow, allow);
    return if (h.owned.server.len != 0) h.owned.server else h.probe(allow);
}
