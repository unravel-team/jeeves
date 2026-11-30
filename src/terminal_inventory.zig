// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const host = @import("terminal_host.zig");
const herdr = @import("terminal_herdr.zig");
const inventory = @import("inventory.zig");
const vcs = @import("vcs.zig");
pub fn tabs(i: Instance, all: []inventory.Issue, errors: *std.array_list.Managed([]const u8)) ![]inventory.Session {
    var result: std.array_list.Managed(inventory.Session) = .init(i.r.a);
    const selected = host.selection(i) catch |err| {
        try errors.append(vcs.errorText(i, err));
        return result.items;
    };
    if (std.mem.eql(u8, selected.terminal.backend, "rex")) {
        const terminal = host.read(i) catch |err| {
            try errors.append(vcs.errorText(i, err));
            return result.items;
        };
        return inventory.hostTabs(i, terminal, all, errors);
    }
    const bytes = herdr.output(i, "", &.{ "session", "list", "--json" }) catch |err| {
        try errors.append(vcs.errorText(i, err));
        return result.items;
    };
    const listing = i.r.json(struct { sessions: ?[]struct { running: bool = false, socket_path: []const u8 = "", connection_error: []const u8 = "" } = null }, bytes) catch {
        try errors.append("invalid Herdr server inventory");
        return result.items;
    };
    const servers = listing.sessions orelse {
        try errors.append("invalid Herdr server inventory");
        return result.items;
    };
    var sockets: std.array_list.Managed([]const u8) = .init(i.r.a);
    for (servers) |s| {
        if (s.connection_error.len != 0) try errors.append(try std.fmt.allocPrint(i.r.a, "Herdr server {s}: connection unavailable", .{s.socket_path}));
        if (s.running) try sockets.append(s.socket_path);
    }
    if (selected.terminal.server.len != 0) try sockets.append(selected.terminal.server);
    if (std.mem.eql(u8, i.r.env.get("HERDR_ENV") orelse "", "1")) if (i.r.env.get("HERDR_SOCKET_PATH")) |s| if (s.len != 0) {
        try sockets.append(s);
    };
    var seen = std.StringHashMap(void).init(i.r.a);
    for (sockets.items) |s_| {
        const socket = if (std.mem.startsWith(u8, s_, "unix://")) s_[7..] else s_;
        if (seen.contains(socket)) continue;
        try seen.put(socket, {});
        if (!std.fs.path.isAbsolute(socket)) {
            try errors.append("Herdr reported a non-local server path");
            continue;
        }
        _ = herdr.probe(i, socket) catch |err| {
            try errors.append(vcs.errorText(i, err));
            continue;
        };
        const terminal: host.Host = .{ .i = i, .owned = .{ .backend = "herdr", .server = try std.mem.concat(i.r.a, u8, &.{ "unix://", socket }) }, .socket = socket };
        try result.appendSlice(try inventory.hostTabs(i, terminal, all, errors));
    }
    return result.items;
}
