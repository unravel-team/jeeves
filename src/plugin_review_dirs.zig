// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const store = @import("plugin_store.zig");
const auth = @import("plugin_runtime.zig");
const instance = @import("instance.zig");
const eq = @import("plugin_manifest.zig").eq;
const Paths = std.array_list.Managed([]const u8);

// Only the installation's operator configuration is an authority for grants.
pub fn appendApproved(s: store.Store, home: []const u8, id: []const u8, config: []const u8, dirs: *Paths) !void {
    const grants = try s.r.json(struct { review_dirs: ?[]const []const u8 = null }, config);
    const values = grants.review_dirs orelse if (eq(id, "session_learning")) try legacyLearningDirs(s, config) else return;
    for (values) |value| {
        if (value.len == 0) continue;
        const path = try instance.canonicalFuture(s.r, try instance.resolvePath(s.r, home, value));
        if (eq(path, "/") or eq(path, s.r.env.get("HOME") orelse "") or auth.overlaps(path, s.root) or auth.overlaps(path, try auth.path(s))) return s.r.fail("unsafe review directory: {s}", .{path});
        try dirs.append(path);
    }
}

fn legacyLearningDirs(s: store.Store, config: []const u8) ![]const []const u8 {
    const c = try s.r.json(struct {
        output_dir: []const u8 = "",
        sources: struct { pi: []const u8 = "", claude: []const u8 = "", claude_live: []const u8 = "", agy: []const u8 = "" } = .{},
    }, config);
    return s.r.a.dupe([]const u8, &.{ c.output_dir, c.sources.pi, c.sources.claude, c.sources.claude_live, c.sources.agy });
}
