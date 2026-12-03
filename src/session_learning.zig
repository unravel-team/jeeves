// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const vcs = @import("vcs.zig");
pub const Config = struct {
    workspace: []const u8 = "",
    persona: []const u8 = "",
    sources: @import("learning_activity.zig").Sources = .{},
    initial_since: []const u8 = "",
    output_dir: []const u8 = "",
    rem_skill_path: []const u8 = "",
    local_policy: []const u8 = "",
    global_policy: []const u8 = "",
    global_policy_sha256: []const u8 = "",
    tools: struct { rem: []const u8 = "" } = .{},
};
pub fn loadConfig(i: Instance, bytes: []const u8) !Config {
    var c = try i.r.json(Config, bytes);
    if (!@import("plugin_manifest.zig").name(c.persona, false)) return i.r.fail("session-learning.persona must be a valid name", .{});
    if (c.workspace.len == 0) return i.r.fail("session-learning.workspace is required", .{});
    c.workspace = try i.r.realPath(try @import("instance.zig").resolvePath(i.r, i.root, c.workspace));
    inline for (.{ "output_dir", "rem_skill_path", "local_policy", "global_policy" }) |name| {
        if (@field(c, name).len == 0) return i.r.fail("session-learning.{s} is required", .{name});
        @field(c, name) = try @import("instance.zig").resolvePath(i.r, i.root, @field(c, name));
    }
    inline for (.{ "pi", "claude", "claude_live", "agy" }) |name| if (@field(c.sources, name).len > 0) {
        @field(c.sources, name) = try @import("instance.zig").resolvePath(i.r, i.root, @field(c.sources, name));
    };
    if (c.tools.rem.len == 0) return i.r.fail("session-learning.tools.rem is required", .{});
    if (c.global_policy_sha256.len == 0) return i.r.fail("session-learning.global_policy_sha256 is required", .{});
    if (c.sources.pi.len == 0 and c.sources.claude.len == 0 and c.sources.agy.len == 0) return i.r.fail("session-learning.sources requires at least one root", .{});
    if (std.mem.indexOfScalar(u8, c.tools.rem, '/') != null) c.tools.rem = try @import("instance.zig").resolvePath(i.r, i.root, c.tools.rem);
    _ = @import("rfc3339.zig").timestamp(c.initial_since) catch return i.r.fail("session-learning.initial_since must be RFC3339", .{});
    c.output_dir = try @import("instance.zig").canonicalFuture(i.r, c.output_dir);
    if (vcs.contained(i.root, c.output_dir)) return i.r.fail("session-learning.output_dir must be outside the coordination instance", .{});
    return c;
}
pub fn preflight(i: Instance, c: Config, workspace: []const u8) !void {
    for ([_][]const u8{ "workspace policy", "rem skill" }, [_][]const u8{ c.local_policy, c.rem_skill_path }) |name, path| {
        const st = std.Io.Dir.cwd().statFile(i.r.io, path, .{}) catch return i.r.fail("{s} missing or not regular", .{name});
        if (st.kind != .file) return i.r.fail("{s} missing or not regular", .{name});
    }
    const policy = (i.r.read(c.global_policy) catch null) orelse return i.r.fail("global policy unavailable", .{});
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(policy, &hash, .{});
    const hex = std.fmt.bytesToHex(hash, .lower);
    if (!std.mem.eql(u8, &hex, c.global_policy_sha256)) return i.r.fail("global policy changed; operator must review the workspace policy and recorded hash", .{});
    if (try vcs.useJJ(i, workspace)) {
        _ = try i.command(i.config.tools.jj, &.{ "--repository", workspace, "status" });
        const safe = try i.command(i.config.tools.jj, &.{ "--repository", workspace, "log", "--no-graph", "-r", "@ & empty() ~ merges()", "-T", "commit_id" });
        const conflicts = try i.command(i.config.tools.jj, &.{ "--repository", workspace, "log", "--no-graph", "-r", "conflicts() & ancestors(@)", "-T", "commit_id" });
        if (std.mem.trim(u8, safe, " \r\n\t").len == 0 or std.mem.trim(u8, conflicts, " \r\n\t").len > 0) return i.r.fail("workspace working change must be fresh/empty and conflict-free", .{});
    } else {
        if (std.mem.trim(u8, try vcs.gitRead(i, workspace, &.{ "status", "--porcelain=v1", "--untracked-files=all" }), " \t\r\n").len > 0) return i.r.fail("workspace working tree must be clean and conflict-free", .{});
        _ = try vcs.gitRead(i, workspace, &.{ "rev-parse", "--verify", "HEAD" });
        for ([_][]const u8{ "MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "rebase-merge", "rebase-apply", "sequencer" }) |marker| {
            const path = std.mem.trim(u8, try vcs.gitRead(i, workspace, &.{ "rev-parse", "--git-path", marker }), " \r\n\t");
            if (vcs.exists(i, try @import("instance.zig").resolvePath(i.r, workspace, path))) return i.r.fail("workspace has an unfinished Git operation: {s}", .{marker});
        }
    }
    if (i.config.tools.br.len == 0 or @import("agents.zig").executable(i.config, i.config.agents.worker.program).len == 0) return i.r.fail("tools.br and worker executable are required", .{});
}
