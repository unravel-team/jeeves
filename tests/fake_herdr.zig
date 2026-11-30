// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
//! CLI-shaped read-only Herdr responses. No server socket is contacted.
const std = @import("std");
pub fn run(a: std.mem.Allocator, io: std.Io, root: []const u8, args: []const []const u8) ![]const u8 {
    if (args.len == 2 and std.mem.eql(u8, args[1], "--version")) return "herdr 0.9.5\n";
    if (args.len < 3) return error.InvalidHerdrProtocol;
    const mode = std.Io.Dir.cwd().readFileAlloc(io, try std.fs.path.join(a, &.{ root, "herdr-mode" }), a, .limited(1024)) catch "";
    const group = args[1];
    const op = args[2];
    const cwd = try std.fs.path.join(a, &.{ root, "home" });
    const pane = .{ .pane_id = "pane:manager", .workspace_id = if (std.mem.eql(u8, mode, "moved-pane")) "workspace:foreign" else "workspace:1", .tab_id = "tab:manager" };
    const result = if (std.mem.eql(u8, group, "workspace") and std.mem.eql(u8, op, "list")) try std.json.Stringify.valueAlloc(a, .{ .type = "workspace_list", .workspaces = .{.{ .workspace_id = "workspace:1", .label = "Jeeves" }} }, .{}) else if (std.mem.eql(u8, group, "workspace") and std.mem.eql(u8, op, "get")) try std.json.Stringify.valueAlloc(a, .{ .type = "workspace_info", .workspace = .{ .workspace_id = "workspace:1", .label = "Jeeves" } }, .{}) else if (std.mem.eql(u8, group, "tab") and std.mem.eql(u8, op, "list")) try std.json.Stringify.valueAlloc(a, .{ .type = "tab_list", .tabs = .{.{ .tab_id = "tab:manager", .workspace_id = "workspace:1", .label = "Jeeves agent", .pane_count = 1 }} }, .{}) else if (std.mem.eql(u8, group, "pane") and std.mem.eql(u8, op, "list")) try std.json.Stringify.valueAlloc(a, .{ .type = "pane_list", .panes = .{pane} }, .{}) else if (std.mem.eql(u8, group, "pane") and std.mem.eql(u8, op, "current")) blk: {
        if (args.len != 5 or !std.mem.eql(u8, args[3], "--pane") or !std.mem.eql(u8, args[4], "pane:caller-alias")) return error.FocusedPaneFallback;
        break :blk try std.json.Stringify.valueAlloc(a, .{ .type = "pane_current", .pane = .{ .pane_id = "pane:caller", .workspace_id = "workspace:caller", .tab_id = "tab:caller" } }, .{});
    } else if (std.mem.eql(u8, group, "pane") and std.mem.eql(u8, op, "get")) try std.json.Stringify.valueAlloc(a, .{ .type = "pane_info", .pane = pane }, .{}) else if (std.mem.eql(u8, group, "pane") and std.mem.eql(u8, op, "process-info")) try std.json.Stringify.valueAlloc(a, .{ .type = "pane_process_info", .process_info = .{ .pane_id = "pane:manager", .shell_pid = 0, .foreground_process_group_id = 0, .foreground_processes = .{.{ .pid = std.c.getppid(), .argv0 = "claude", .cwd = cwd }} } }, .{}) else return error.UnsupportedHerdrOperation;
    const operation = try std.mem.replaceOwned(u8, a, op, "-", "_");
    const id = if (std.mem.eql(u8, mode, "wrong-id")) "cli:wrong" else try std.fmt.allocPrint(a, "cli:{s}:{s}", .{ group, operation });
    return std.fmt.allocPrint(a, "{{\"id\":{s},\"result\":{s}}}\n", .{ try std.json.Stringify.valueAlloc(a, id, .{}), result });
}
