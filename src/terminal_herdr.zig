// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const host = @import("terminal_host.zig");
const process = @import("process.zig");
const eql = std.mem.eql;
pub const Workspace = struct { workspace_id: []const u8 = "", label: []const u8 = "" };
pub const Tab = struct { tab_id: []const u8 = "", workspace_id: []const u8 = "", label: []const u8 = "", pane_count: usize = 0 };
pub const Pane = struct { pane_id: []const u8 = "", workspace_id: []const u8 = "", tab_id: []const u8 = "", title: []const u8 = "", terminal_title_stripped: []const u8 = "" };
pub const Process = struct { pane_id: []const u8 = "", shell_pid: i32 = 0, foreground_process_group_id: i32 = 0, foreground_processes: []host.Process = &.{} };
pub const Result = struct { type: []const u8 = "", version: []const u8 = "", protocol: u32 = 0, workspaces: ?[]Workspace = null, workspace: Workspace = .{}, tabs: ?[]Tab = null, tab: Tab = .{}, panes: ?[]Pane = null, pane: Pane = .{}, root_pane: Pane = .{}, process_info: Process = .{} };
const limit = 1 << 20;
pub fn token(i: Instance) ![]const u8 {
    var b: [16]u8 = undefined;
    try i.r.io.randomSecure(&b);
    return std.fmt.allocPrint(i.r.a, "{x}", .{&b});
}
pub fn output(i: Instance, socket: []const u8, args: []const []const u8) ![]const u8 {
    // Scoped environment copy retains the login PATH but never inherited agent identity.
    var env = try process.cleanEnv(i.r);
    _ = env.swapRemove("HERDR_SOCKET_PATH");
    if (socket.len != 0) try env.put("HERDR_SOCKET_PATH", socket);
    var r = i.r.*;
    r.env = &env;
    const result = process.captureBounded(&r, i.root, try std.mem.concat(i.r.a, []const u8, &.{ &.{"herdr"}, args }), 3, .limited(limit + 1)) catch return i.r.fail("Herdr CLI operation failed; inspect before retrying", .{});
    if (result.term != .exited or result.term.exited != 0) return i.r.fail("Herdr CLI operation failed; inspect before retrying", .{});
    if (result.stdout.len > limit or result.stderr.len > limit) return i.r.fail("Herdr response exceeds one MiB; inspect before retrying", .{});
    return result.stdout;
}
fn decode(i: Instance, bytes: []const u8, id: []const u8, kind: []const u8) !Result {
    const envelope = i.r.json(std.json.Value, bytes) catch return i.r.fail("invalid or failed Herdr {s} response; inspect before retrying", .{kind});
    if (envelope != .object or envelope.object.contains("error")) return i.r.fail("invalid or failed Herdr {s} response; inspect before retrying", .{kind});
    const response_id = envelope.object.get("id") orelse .null;
    const result = envelope.object.get("result") orelse .null;
    if (response_id != .string or !eql(u8, response_id.string, id) or result == .null) return i.r.fail("invalid or failed Herdr {s} response; inspect before retrying", .{kind});
    const decoded = i.r.json(Result, try std.json.Stringify.valueAlloc(i.r.a, result, .{})) catch return i.r.fail("incompatible Herdr {s} response", .{kind});
    if (!eql(u8, decoded.type, kind)) return i.r.fail("incompatible Herdr {s} response", .{kind});
    return decoded;
}
pub fn cli(i: Instance, socket: []const u8, id: []const u8, kind: []const u8, args: []const []const u8) !Result {
    return decode(i, try output(i, socket, args), id, kind);
}
fn ping(i: Instance, socket: []const u8) !Result {
    const id = try std.mem.concat(i.r.a, u8, &.{ "jeeves:", try token(i) });
    const bytes = try std.fmt.allocPrint(i.r.a, "{s}\n", .{try std.json.Stringify.valueAlloc(i.r.a, .{ .id = id, .method = "ping", .params = @as(struct {}, .{}) }, .{})});
    const address = try std.Io.net.UnixAddress.init(socket);
    const stream = try address.connect(i.r.io);
    defer stream.close(i.r.io);
    var wb: [4096]u8 = undefined;
    var writer = stream.writer(i.r.io, &wb);
    try writer.interface.writeAll(bytes);
    try writer.interface.flush();
    const rb = try i.r.a.alloc(u8, limit + 1);
    var reader = stream.reader(i.r.io, rb);
    const line = try reader.interface.takeDelimiterInclusive('\n');
    if (line.len > limit) return error.OversizedResponse;
    return decode(i, line, id, "pong");
}
pub fn probe(i: Instance, socket: []const u8) ![]const u8 {
    if (!std.fs.path.isAbsolute(socket)) return i.r.fail("Herdr requires an existing caller-scoped local server inside Herdr; outside bootstrap is not supported", .{});
    const Race = union(enum) { result: anyerror!Result, timeout: std.Io.Cancelable!void };
    var buffer: [2]Race = undefined;
    var select = std.Io.Select(Race).init(i.r.io, &buffer);
    defer select.cancelDiscard();
    try select.concurrent(.timeout, std.Io.sleep, .{ i.r.io, std.Io.Duration.fromSeconds(3), .awake });
    select.async(.result, ping, .{ i, socket });
    const r = switch (try select.await()) {
        .result => |r| r catch return i.r.fail("Herdr local server unavailable or response incomplete, timed out or oversized; no server was started", .{}),
        .timeout => return i.r.fail("Herdr response incomplete, timed out or oversized; inspect before retrying", .{}),
    };
    if (r.version.len == 0 or r.protocol != 22) return i.r.fail("unsupported Herdr server protocol/version; inspect without restarting or upgrading", .{});
    return std.mem.concat(i.r.a, u8, &.{ "unix://", socket });
}
fn escaped(i: Instance, socket: []const u8) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(i.r.a);
    for (socket) |c| {
        if (std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c == '.' or c == '~') try out.writer.writeByte(c) else if (c == ' ') try out.writer.writeByte('+') else try out.writer.print("%{X:0>2}", .{c});
    }
    return out.toOwnedSlice();
}
pub fn group(i: Instance, socket: []const u8, id: []const u8) ![]const u8 {
    return std.mem.concat(i.r.a, u8, &.{ "herdr:", try escaped(i, socket), ":", id });
}
pub fn ungroup(i: Instance, socket: []const u8, ref: []const u8) ![]const u8 {
    const prefix = try group(i, socket, "");
    if (!std.mem.startsWith(u8, ref, prefix) or ref.len == prefix.len) return i.r.fail("Herdr resource is outside the owned server scope", .{});
    return ref[prefix.len..];
}
pub fn resolve(i: Instance, server: []const u8) ![]const u8 {
    var socket = if (std.mem.startsWith(u8, server, "unix://")) server[7..] else server;
    if (server.len == 0) {
        if (!eql(u8, i.r.env.get("HERDR_ENV") orelse "", "1") or (if (i.r.env.get("HERDR_PANE_ID")) |p| p.len else @as(usize, 0)) == 0) return i.r.fail("Herdr requires an existing caller-scoped local server inside Herdr; outside bootstrap is not supported", .{});
        socket = i.r.env.get("HERDR_SOCKET_PATH") orelse "";
    }
    if (!std.fs.path.isAbsolute(socket)) return i.r.fail("Herdr requires an absolute local caller socket; no server was started", .{});
    if (server.len == 0) {
        const p = (try cli(i, socket, "cli:pane:current", "pane_current", &.{ "pane", "current", "--pane", i.r.env.get("HERDR_PANE_ID").? })).pane;
        if (p.pane_id.len == 0 or p.workspace_id.len == 0 or p.tab_id.len == 0) return i.r.fail("Herdr caller location is unresolved", .{});
    }
    return socket;
}
pub fn current(i: Instance, socket: []const u8) !host.Location {
    if (!eql(u8, i.r.env.get("HERDR_ENV") orelse "", "1") or (if (i.r.env.get("HERDR_PANE_ID")) |p| p.len else @as(usize, 0)) == 0 or !eql(u8, i.r.env.get("HERDR_SOCKET_PATH") orelse "", socket)) return i.r.fail("no current pane in the owned Herdr server", .{});
    const p = (try cli(i, socket, "cli:pane:current", "pane_current", &.{ "pane", "current", "--pane", i.r.env.get("HERDR_PANE_ID").? })).pane;
    if (p.pane_id.len == 0 or p.workspace_id.len == 0 or p.tab_id.len == 0) return i.r.fail("Herdr current location is incomplete", .{});
    return .{ .terminal = .{ .backend = "herdr", .server = try std.mem.concat(i.r.a, u8, &.{ "unix://", socket }) }, .group = try group(i, socket, p.workspace_id), .tab = p.tab_id, .pane = p.pane_id };
}
pub fn groups(i: Instance, socket: []const u8) ![]host.Session {
    const r = try cli(i, socket, "cli:workspace:list", "workspace_list", &.{ "workspace", "list" });
    const ws = r.workspaces orelse return i.r.fail("Herdr omitted workspace list", .{});
    var list: std.array_list.Managed(host.Session) = .init(i.r.a);
    for (ws) |w| {
        if (w.workspace_id.len == 0) return i.r.fail("Herdr workspace has no ID", .{});
        try list.append(.{ .session_id = try group(i, socket, w.workspace_id), .label = w.label });
    }
    return list.items;
}
pub fn snapshot(i: Instance, socket: []const u8, ref: []const u8) !host.Session {
    const g = try ungroup(i, socket, ref);
    const r = try cli(i, socket, "cli:workspace:get", "workspace_info", &.{ "workspace", "get", g });
    if (!eql(u8, r.workspace.workspace_id, g)) return i.r.fail("Herdr workspace identity changed", .{});
    const tabs = (try cli(i, socket, "cli:tab:list", "tab_list", &.{ "tab", "list", "--workspace", g })).tabs orelse return i.r.fail("Herdr omitted tab list", .{});
    const panes = (try cli(i, socket, "cli:pane:list", "pane_list", &.{ "pane", "list", "--workspace", g })).panes orelse return i.r.fail("Herdr omitted pane list", .{});
    var seen = std.StringHashMap(void).init(i.r.a);
    var windows: std.array_list.Managed(host.Window) = .init(i.r.a);
    for (tabs) |t| {
        if (t.tab_id.len == 0 or !eql(u8, t.workspace_id, g) or seen.contains(t.tab_id)) return i.r.fail("ambiguous Herdr tab topology", .{});
        try seen.put(t.tab_id, {});
        var blocks: std.array_list.Managed(host.Pane) = .init(i.r.a);
        for (panes) |p| if (eql(u8, p.tab_id, t.tab_id)) {
            if (!eql(u8, p.workspace_id, g) or p.pane_id.len == 0) return i.r.fail("Herdr pane moved or lacks identity", .{});
            try blocks.append(.{ .block_id = p.pane_id });
        };
        if (blocks.items.len != t.pane_count) return i.r.fail("Herdr pane topology changed during observation", .{});
        const layers = try i.r.a.alloc(host.Layer, 1);
        layers[0] = .{ .blocks = blocks.items };
        try windows.append(.{ .window_id = t.tab_id, .label = t.label, .layers = layers });
    }
    for (panes) |p| if (!seen.contains(p.tab_id)) return i.r.fail("Herdr pane has an unknown tab", .{});
    return .{ .session_id = ref, .label = r.workspace.label, .windows = windows.items };
}
pub fn pane(i: Instance, socket: []const u8, ref: []const u8, id: []const u8) !Pane {
    const g = try ungroup(i, socket, ref);
    const p = (try cli(i, socket, "cli:pane:get", "pane_info", &.{ "pane", "get", id })).pane;
    if (!eql(u8, p.pane_id, id) or !eql(u8, p.workspace_id, g) or p.tab_id.len == 0) return i.r.fail("Herdr pane moved outside owned location; inspect before retrying", .{});
    return p;
}
pub fn processInfo(i: Instance, socket: []const u8, ref: []const u8, id: []const u8) !Process {
    _ = try pane(i, socket, ref, id);
    const p = (try cli(i, socket, "cli:pane:process_info", "pane_process_info", &.{ "pane", "process-info", "--pane", id })).process_info;
    if (!eql(u8, p.pane_id, id)) return i.r.fail("Herdr process response lacks exact pane identity", .{});
    return p;
}
pub fn foreground(i: Instance, socket: []const u8, ref: []const u8, id: []const u8) !host.Snapshot {
    const location = try pane(i, socket, ref, id);
    const p = try processInfo(i, socket, ref, id);
    if (p.foreground_processes.len != 1) return i.r.fail("Herdr foreground process evidence is missing or ambiguous", .{});
    const observed = p.foreground_processes[0];
    if (observed.pid <= 1 or observed.argv0.len == 0 or observed.cwd.len == 0) return i.r.fail("Herdr foreground process evidence is incomplete", .{});
    return .{ .location = .{ .terminal = .{ .backend = "herdr", .server = try std.mem.concat(i.r.a, u8, &.{ "unix://", socket }) }, .group = ref, .tab = location.tab_id, .pane = id }, .foreground = observed, .is_pane_shell = observed.pid == p.shell_pid and observed.pid == p.foreground_process_group_id, .raw = try i.r.json(std.json.Value, try std.json.Stringify.valueAlloc(i.r.a, p, .{})) };
}
pub fn title(i: Instance, socket: []const u8, ref: []const u8, id: []const u8) ![]const u8 {
    const p = try pane(i, socket, ref, id);
    return if (p.title.len != 0) p.title else p.terminal_title_stripped;
}
pub fn createGroup(i: Instance, socket: []const u8, label: []const u8, cwd: []const u8) ![]const u8 {
    const r = try cli(i, socket, "cli:workspace:create", "workspace_created", &.{ "workspace", "create", "--cwd", cwd, "--label", label, "--no-focus" });
    if (r.workspace.workspace_id.len == 0) return i.r.fail("ambiguous Herdr workspace creation; inspect before retrying", .{});
    return group(i, socket, r.workspace.workspace_id);
}
pub fn closeTab(i: Instance, socket: []const u8, ref: []const u8, tab: []const u8, id: []const u8) !void {
    const g = try ungroup(i, socket, ref);
    const t = (try cli(i, socket, "cli:tab:get", "tab_info", &.{ "tab", "get", tab })).tab;
    if (!eql(u8, t.tab_id, tab) or !eql(u8, t.workspace_id, g) or t.pane_count != 1) return i.r.fail("Herdr tab moved or changed; refusing close", .{});
    if (!eql(u8, (try pane(i, socket, ref, id)).tab_id, tab)) return i.r.fail("Herdr pane changed tabs; refusing close", .{});
    _ = try cli(i, socket, "cli:tab:close", "ok", &.{ "tab", "close", tab });
}
