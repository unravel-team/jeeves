// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
//! Stateful Beads fake for ownership transitions, not a replacement ledger.
const std = @import("std");
const Issue = struct { id: []const u8, issue_type: []const u8 = "task", assignee: []const u8 = "", title: []const u8 = "Synthetic task", status: []const u8 = "open", labels: []const []const u8 = &.{} };
fn flag(args: []const []const u8, key: []const u8) ?[]const u8 {
    for (args, 0..) |arg, n| if (std.mem.eql(u8, arg, key) and n + 1 < args.len) return args[n + 1];
    return null;
}
fn has(labels: []const []const u8, key: []const u8) bool {
    for (labels) |label| if (std.mem.eql(u8, label, key)) return true;
    return false;
}
pub fn run(a: std.mem.Allocator, io: std.Io, root: []const u8, args: []const []const u8) ![]const u8 {
    const ledger = try std.fs.path.join(a, &.{ root, "output/ledger.json" });
    const data = std.Io.Dir.cwd().readFileAlloc(io, ledger, a, .limited(1024 * 1024)) catch |err| switch (err) {
        error.FileNotFound => return std.Io.Dir.cwd().readFileAlloc(io, try std.fs.path.join(a, &.{ root, "br-response" }), a, .limited(1024 * 1024)),
        else => return err,
    };
    const rows = (try std.json.parseFromSlice([]Issue, a, data, .{ .allocate = .alloc_always })).value;
    if (args.len < 2) return error.InvalidBeadsProtocol;
    const command = args[1];
    const learning_path = try std.fs.path.join(a, &.{ root, "output/learning-ledger.json" });
    if (std.mem.eql(u8, command, "create")) {
        const description = flag(args, "--description") orelse return error.MissingFakeDescription;
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = learning_path, .data = try std.json.Stringify.valueAlloc(a, .{ .id = "learning.1", .title = args[2], .description = description, .comments = @as([]const []const u8, &.{}) }, .{}), .flags = .{ .permissions = .fromMode(0o600) } });
        return "{\"id\":\"learning.1\"}\n";
    }
    if (std.mem.eql(u8, command, "comments")) {
        if (args.len < 5 or !std.mem.eql(u8, args[2], "add") or !std.mem.eql(u8, args[3], "learning.1")) return error.InvalidFakeComment;
        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, learning_path, a, .limited(1024 * 1024));
        var issue = (try std.json.parseFromSlice(std.json.Value, a, bytes, .{ .allocate = .alloc_always })).value;
        try issue.object.getPtr("comments").?.array.append(.{ .string = args[4] });
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = learning_path, .data = try std.json.Stringify.valueAlloc(a, issue, .{}), .flags = .{ .permissions = .fromMode(0o600) } });
        return "{}\n";
    }
    if (std.mem.eql(u8, command, "sync")) return "{}\n";
    var selected: std.array_list.Managed(Issue) = .init(a);
    if (std.mem.eql(u8, command, "update")) {
        if (args.len < 3) return error.InvalidBeadsProtocol;
        var found = false;
        for (rows) |*row| if (std.mem.eql(u8, row.id, args[2])) {
            found = true;
            if (flag(args, "--assignee")) |assignee| row.assignee = assignee;
            if (flag(args, "--add-label")) |label| if (!has(row.labels, label)) {
                const labels = try a.alloc([]const u8, row.labels.len + 1);
                @memcpy(labels[0..row.labels.len], row.labels);
                labels[row.labels.len] = label;
                row.labels = labels;
            };
            if (flag(args, "--remove-label")) |label| {
                var labels: std.array_list.Managed([]const u8) = .init(a);
                for (row.labels) |old| if (!std.mem.eql(u8, old, label)) try labels.append(old);
                row.labels = labels.items;
            }
        };
        if (!found) return error.UnknownFakeIssue;
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = ledger, .data = try std.json.Stringify.valueAlloc(a, rows, .{}), .flags = .{ .permissions = .fromMode(0o600) } });
        return "{}\n";
    }
    for (rows) |row| {
        if (std.mem.eql(u8, command, "show")) {
            if (args.len > 2 and std.mem.eql(u8, row.id, args[2])) try selected.append(row);
            continue;
        }
        if (!std.mem.eql(u8, command, "list") and !std.mem.eql(u8, command, "ready")) return error.UnsupportedBeadsOperation;
        if (flag(args, "--status")) |status| {
            if (!std.mem.eql(u8, status, "all") and !std.mem.eql(u8, row.status, status)) continue;
        }
        if (flag(args, "--assignee")) |assignee| {
            if (!std.mem.eql(u8, row.assignee, assignee)) continue;
        }
        if (flag(args, "--type")) |kind| {
            if (!std.mem.eql(u8, row.issue_type, kind)) continue;
        }
        if (flag(args, "--label")) |label| {
            if (!has(row.labels, label)) continue;
        }
        if (std.mem.eql(u8, command, "ready") and (!std.mem.eql(u8, row.status, "open") or !has(row.labels, "jeeves:ready"))) continue;
        try selected.append(row);
    }
    return std.json.Stringify.valueAlloc(a, selected.items, .{});
}
