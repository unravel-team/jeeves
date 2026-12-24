// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const inventory = @import("inventory.zig");
const vcs = @import("vcs.zig");
const V = std.json.Value;
pub fn value(i: Instance, v: anytype) !V {
    const bytes = try std.json.Stringify.valueAlloc(i.r.a, v, .{});
    return (try std.json.parseFromSlice(V, i.r.a, bytes, .{ .allocate = .alloc_always })).value;
}
pub fn put(i: Instance, row: *V, key: []const u8, v: anytype) !void {
    try row.object.put(i.r.a, key, try value(i, v));
}
fn refs(i: Instance, row: *V, path: []const u8, keep: []const u8, all: []inventory.Issue, cwds: []const []const u8) !void {
    try put(i, row, "open_beads", try inventory.references(i, all, &.{path}, true, false));
    try put(i, row, "kept_by_jeeves_config", std.mem.indexOf(u8, keep, path) != null);
    var used = false;
    for (cwds) |cwd| {
        if (vcs.contained(path, cwd)) used = true;
    }
    try put(i, row, "in_use_by_tab", used);
}
fn keepWalk(i: Instance, path: []const u8, out: *std.Io.Writer) anyerror!void {
    const st = std.Io.Dir.cwd().statFile(i.r.io, path, .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return i.r.failPath("lstat", path, err),
    };
    if (st.kind == .directory) {
        for (try vcs.directories(i, path)) |name| try keepWalk(i, try i.r.path(&.{ path, name }), out);
    } else if (st.kind == .file) {
        try out.writeAll((try i.r.read(path)).?);
        try out.writeByte('\n');
    }
}
fn extras(i: Instance, row: *V, path: []const u8, tracked: []const u8, delimiter: u8, errors: *std.array_list.Managed([]const u8)) !void {
    var tops = std.StringHashMap(void).init(i.r.a);
    try tops.put(".jj", {});
    try tops.put(".git", {});
    var lines = std.mem.splitScalar(u8, tracked, delimiter);
    while (lines.next()) |line| {
        const top = line[0..(std.mem.indexOfScalar(u8, line, '/') orelse line.len)];
        try tops.put(top, {});
    }
    const entries = vcs.directories(i, path) catch |err| {
        const message = vcs.errorText(i, err);
        try errors.append(message);
        try put(i, row, "extras_error", message);
        return;
    };
    var cache: std.array_list.Managed([]const u8) = .init(i.r.a);
    var other: std.array_list.Managed([]const u8) = .init(i.r.a);
    for (entries) |name| if (!tops.contains(name)) {
        var known = false;
        for ([_][]const u8{ "node_modules", ".venv", "target", "dist", "build", "__pycache__", ".pytest_cache", ".ruff_cache", ".mypy_cache", ".cpcache", ".clj-kondo", ".lsp", ".DS_Store", ".next", ".cache", ".hypothesis", "test-results" }) |c| {
            if (std.mem.eql(u8, name, c)) known = true;
        }
        if (known) try cache.append(name) else try other.append(name);
    };
    try put(i, row, "extras", .{ .cache = cache.items, .other = other.items });
}
fn appendError(i: Instance, row: *V, key: []const u8, err: anyerror, errors: *std.array_list.Managed([]const u8)) !void {
    const message = vcs.errorText(i, err);
    try errors.append(message);
    try put(i, row, key, message);
}
pub fn unlanded(i: Instance, path: Str, revision: Str) !Str {
    // A topic bookmark does not mean the work reached main.
    const revset = try std.fmt.allocPrint(i.r.a, "(::{s} ~ ::(trunk() | bookmarks(exact:\"main\"))) ~ empty()", .{revision});
    return vcs.jjRead(i, path, &.{ "log", "--no-graph", "-r", revset, "-T", "change_id.short() ++ \" \" ++ description.first_line() ++ \"\\n\"" });
}

fn inspect(i: Instance, row: *V, root: Str, path: []const u8, head: []const u8, jj: bool, errors: *std.array_list.Managed([]const u8)) !void {
    const status = (if (jj) i.command(i.config.tools.jj, &.{ "--color=never", "-R", path, "status" }) else vcs.gitRead(i, path, &.{ "status", "--porcelain=v1", "--untracked-files=all" })) catch |err| blk: {
        try appendError(i, row, "error", err, errors);
        break :blk null;
    };
    try put(i, row, "clean", if (status) |s| (if (jj) std.mem.startsWith(u8, s, "The working copy has no changes") else s.len == 0) else false);
    const commits = (if (jj) unlanded(i, path, "@") else vcs.gitRead(i, root, &.{ "log", "--format=%h %s", head, "--not", "HEAD", "--remotes" })) catch |err| blk: {
        try appendError(i, row, "unlanded_commits", err, errors);
        break :blk null;
    };
    if (commits) |text| try put(i, row, "unlanded_commits", try vcs.lines(i, text));
    const tracked = (if (jj) vcs.jjRead(i, path, &.{ "file", "list", "-r", "@", "-T", "path ++ \"\\n\"" }) else vcs.gitRead(i, path, &.{ "ls-files", "-z" })) catch |err| blk: {
        try appendError(i, row, "extras_error", err, errors);
        break :blk null;
    };
    if (tracked) |text| try extras(i, row, path, text, if (jj) '\n' else 0, errors);
}
pub fn pointer(i: Instance, path: []const u8) ![]const u8 {
    const meta = try i.r.path(&.{ path, ".jj" });
    const dir = std.Io.Dir.cwd().statFile(i.r.io, meta, .{ .follow_symlinks = false }) catch return "";
    if (dir.kind != .directory) return "";
    const marker = try i.r.path(&.{ path, ".jj/repo" });
    const st = std.Io.Dir.cwd().statFile(i.r.io, marker, .{ .follow_symlinks = false }) catch return "";
    if (st.kind != .file) return "";
    const text = std.mem.trim(u8, (try i.r.read(marker)) orelse return "", " \t\r\n");
    return @import("instance.zig").canonicalFuture(i.r, try i.r.path(&.{ std.fs.path.dirname(marker).?, text }));
}
// jj omits root() for both old registrations and deleted directories.
// Only the latter has a recorded path in the workspace root diagnostic.
pub fn missingRoot(i: Instance, repo: Str, name: Str) !Str {
    if (name.len == 0 or std.mem.eql(u8, name, "default")) return "";
    const result = try @import("process.zig").captureBounded(i.r, i.root, &.{ i.config.tools.jj, "--ignore-working-copy", "--color=never", "-R", repo, "workspace", "root", "--name", name }, 5, .limited(16384));
    const prefix = "Error: Cannot resolve absolute workspace path: ";
    const suffix = "\nCaused by: No such file or directory (os error 2)";
    const msg = std.mem.trimEnd(u8, result.stderr, "\r\n");
    if (result.term != .exited or result.term.exited != 1 or !std.mem.startsWith(u8, msg, prefix) or !std.mem.endsWith(u8, msg, suffix)) return "";
    const path = msg[prefix.len .. msg.len - suffix.len];
    if (!std.fs.path.isAbsolute(path) or std.mem.indexOfAny(u8, path, "\t\r\n") != null) return "";
    return i.r.path(&.{path});
}

pub fn workspaceList(i: Instance, root: []const u8) ![]const u8 {
    return vcs.jjRead(i, root, &.{ "workspace", "list", "-T", "name ++ \"\\t\" ++ self.root() ++ \"\\n\"" });
}
const Str = []const u8;

// After forget, even a modified folder reports "No working copy". Read the
// checkout's own operation and compare against its tree, not today's trunk.
// A private index keeps Git away from the primary checkout's staging area.
pub fn forgottenState(i: Instance, root: Str, path: Str) !enum { clean, dirty, unlanded } {
    const state = try vcs.jjRead(i, path, &.{ "debug", "working-copy" });
    const prefix = "Current operation: OperationId(\"";
    const start = (std.mem.indexOf(u8, state, prefix) orelse return error.UnknownCheckout) + prefix.len;
    const op = state[start..][0 .. std.mem.indexOfScalar(u8, state[start..], '"') orelse return error.UnknownCheckout];
    if (op.len != 128 or std.mem.indexOfNone(u8, op, "0123456789abcdef") != null) return error.UnknownCheckout;
    const commit = try vcs.jjRead(i, path, &.{ "--at-op", op, "log", "--no-graph", "-r", "@", "-T", "commit_id" });
    if (commit.len != 40 or std.mem.indexOfNone(u8, commit, "0123456789abcdef") != null) return error.UnknownCheckout;
    if ((try unlanded(i, root, commit)).len > 0) return .unlanded;
    const git = std.mem.trimEnd(u8, try vcs.jjRead(i, root, &.{ "git", "root" }), "\r\n");
    if (!std.fs.path.isAbsolute(git)) return error.UnknownCheckout;
    var random: [16]u8 = undefined;
    try i.r.io.randomSecure(&random);
    const tmp_base = i.r.env.get("TMPDIR") orelse "/tmp";
    const tmp_root = if (tmp_base.len > 0 and std.fs.path.isAbsolute(tmp_base)) tmp_base else "/tmp";
    const scratch = try i.r.path(&.{ tmp_root, try std.fmt.allocPrint(i.r.a, "jeeves-idx-{x}", .{&random}) });
    const dir = std.Io.Dir.cwd();
    try dir.createDir(i.r.io, scratch, .fromMode(0o700));
    defer dir.deleteTree(i.r.io, scratch) catch {};
    const index = try i.r.path(&.{ scratch, "index" });
    const args = &[_]Str{ try std.mem.concat(i.r.a, u8, &.{ "GIT_INDEX_FILE=", index }), i.config.tools.git, "--git-dir", git, "--work-tree", path, "-C", path, "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null" };
    _ = try i.command("/usr/bin/env", try std.mem.concat(i.r.a, Str, &.{ args, &.{ "read-tree", commit } }));
    const diff = try i.command("/usr/bin/env", try std.mem.concat(i.r.a, Str, &.{ args, &.{ "diff", "--no-ext-diff", "--no-textconv", "--name-only", commit, "--" } }));
    if (diff.len != 0) return .dirty;
    const extra = try i.command("/usr/bin/env", try std.mem.concat(i.r.a, Str, &.{ args, &.{ "ls-files", "--others", "--exclude-standard", "--exclude=/.jj/" } }));
    return if (extra.len == 0) .clean else .dirty;
}

pub fn checkRegistered(i: Instance, path: Str) !void {
    var row = try value(i, .{ .path = path });
    var errors: std.array_list.Managed(Str) = .init(i.r.a);
    try inspect(i, &row, path, path, "", true, &errors);
    if (errors.items.len != 0) return i.r.fail("cannot verify workspace: {s}", .{errors.items[0]});
    if (!row.object.get("clean").?.bool) return i.r.fail("uncommitted edits", .{});
    if (row.object.get("unlanded_commits").?.array.items.len != 0) return i.r.fail("unlanded commits", .{});
}

fn repository(i: Instance, tree: []const u8, root: []const u8, legacy_layout: bool, target: ?Str, keep: []const u8, all: []inventory.Issue, cwds: []const []const u8, errors: *std.array_list.Managed([]const u8), result: *std.array_list.Managed(V)) !void {
    const jj = try vcs.useJJ(i, root);
    if (!jj and !vcs.exists(i, try i.r.path(&.{ root, ".git" }))) return;
    const listing = (if (jj) workspaceList(i, root) else vcs.gitRead(i, root, &.{ "worktree", "list", "--porcelain", "-z" })) catch |err| {
        const message = vcs.errorText(i, err);
        try errors.append(if (jj) try std.fmt.allocPrint(i.r.a, "jj workspace list in {s}: {s}", .{ root, message }) else message);
        return;
    };
    var registered = std.StringHashMap(void).init(i.r.a);
    try registered.put(root, {});
    var records = std.mem.splitSequence(u8, listing, if (jj) "\n" else "\x00\x00");
    while (records.next()) |record| {
        if (record.len == 0) continue;
        var name: []const u8 = "";
        var path: []const u8 = "";
        var head: []const u8 = "";
        var branch: []const u8 = "";
        var locked: ?[]const u8 = null;
        var prunable: ?[]const u8 = null;
        if (jj) {
            const at = std.mem.indexOfScalar(u8, record, '\t') orelse {
                try errors.append(try std.mem.concat(i.r.a, u8, &.{ "invalid jj workspace list in ", root }));
                continue;
            };
            name = record[0..at];
            path = record[at + 1 ..];
            if (path.len == 0) path = try missingRoot(i, root, name);
            if (path.len == 0) {
                try result.append(try value(i, .{ .repo = root, .name = name, .path = @as(?[]const u8, null), .exists = false, .open_beads = @as([]inventory.Issue, &.{}), .kept_by_jeeves_config = false, .in_use_by_tab = false }));
                continue;
            }
        } else {
            var fields = std.mem.splitScalar(u8, record, 0);
            while (fields.next()) |field| {
                const at = std.mem.indexOfScalar(u8, field, ' ') orelse field.len;
                const key = field[0..at];
                const v = if (at < field.len) field[at + 1 ..] else "";
                if (std.mem.eql(u8, key, "worktree")) path = v else if (std.mem.eql(u8, key, "HEAD")) head = v else if (std.mem.eql(u8, key, "branch")) branch = if (std.mem.startsWith(u8, v, "refs/heads/")) v[11..] else v else if (std.mem.eql(u8, key, "locked")) locked = v else if (std.mem.eql(u8, key, "prunable")) prunable = v;
            }
            if (path.len == 0) continue;
            name = std.fs.path.basename(path);
        }
        const original = path;
        path = try @import("instance.zig").canonicalFuture(i.r, path);
        try registered.put(path, {});
        // Keep every listing for duplicate registrations, but only probe the requested path.
        if (target) |id| if (!std.mem.eql(u8, path, id)) continue;
        if ((jj and (std.mem.eql(u8, name, "default") or !std.mem.eql(u8, original, path))) or std.mem.eql(u8, path, root)) continue;
        if (!vcs.contained(tree, path)) {
            try errors.append(try std.mem.concat(i.r.a, u8, &.{ if (jj) "workspace outside repositories.root: " else "worktree outside repositories.root: ", path }));
            continue;
        }
        const exists = (try vcs.canonicalDir(i, tree, path)) != null;
        var row = try value(i, .{ .repo = root, .name = name, .path = path, .exists = exists });
        if (!jj) try put(i, &row, "branch", branch);
        if (locked) |v| try put(i, &row, "locked", v);
        if (prunable) |v| try put(i, &row, "prunable", v);
        if (exists) try inspect(i, &row, root, path, head, jj, errors);
        try refs(i, &row, path, keep, all, cwds);
        try result.append(row);
    }
    if (!legacy_layout) return;
    // An empty listing is not evidence that the sibling was forgotten.
    if (jj and std.mem.trim(u8, listing, " \r\n\t").len == 0) {
        try errors.append("empty jj workspace list");
        return;
    }
    const parent = std.fs.path.dirname(root).?;
    const base = std.fs.path.basename(root);
    const prefix = try std.mem.concat(i.r.a, u8, &.{ base[0 .. base.len - 5], "." });
    const repo_pointer = try @import("instance.zig").canonicalFuture(i.r, try i.r.path(&.{ root, ".jj/repo" }));
    for (try vcs.directories(i, parent)) |entry| {
        if (!std.mem.startsWith(u8, entry, prefix) or entry.len == prefix.len) continue;
        const candidate = try i.r.path(&.{ parent, entry });
        if (target) |id| if (!std.mem.eql(u8, candidate, id)) continue;
        const path = (try vcs.canonicalDir(i, tree, candidate)) orelse continue;
        if (!std.mem.eql(u8, path, candidate)) continue;
        if (registered.contains(path)) continue;
        const contents = vcs.directories(i, path) catch |err| blk: {
            try errors.append(vcs.errorText(i, err));
            break :blk null;
        };
        var row = try value(i, .{ .repo = root, .name = @as(?[]const u8, null), .path = path, .exists = true, .not_a_workspace = true, .empty_dir = if (contents) |c| c.len == 0 else false });
        if (jj) {
            const p = try pointer(i, path);
            const empty = row.object.get("empty_dir").?.bool;
            const forgotten = std.mem.eql(u8, p, repo_pointer) or empty;
            try put(i, &row, "forgotten_workspace", forgotten);
            if (forgotten) {
                const state = if (empty) .clean else forgottenState(i, root, path) catch |err| blk: {
                    try appendError(i, &row, "error", err, errors);
                    break :blk .dirty;
                };
                try put(i, &row, "clean", state != .dirty);
                try put(i, &row, "forgotten_unlanded", state == .unlanded);
            }
            try put(i, &row, "other_repo", if (p.len > 0 and !std.mem.eql(u8, p, repo_pointer)) std.fs.path.dirname(std.fs.path.dirname(p).?) else null);
        }
        try refs(i, &row, path, keep, all, cwds);
        try result.append(row);
    }
}
const Shared = struct { tree: Str, target: ?Str, keep: Str, all: []inventory.Issue, cwds: []const Str };
const Unit = struct { root: Str, legacy_layout: bool, shared: *const Shared };
const Found = struct { rows: []V, errors: []Str };
fn unit(i: Instance, u: Unit) !Found {
    var errors: std.array_list.Managed(Str) = .init(i.r.a);
    var rows: std.array_list.Managed(V) = .init(i.r.a);
    try repository(i, u.shared.tree, u.root, u.legacy_layout, u.shared.target, u.shared.keep, u.shared.all, u.shared.cwds, &errors, &rows);
    return .{ .rows = rows.items, .errors = errors.items };
}
pub fn run(i: Instance, tree: []const u8, all: []inventory.Issue, cwds: []const []const u8, errors: *std.array_list.Managed([]const u8), target: ?Str) ![]V {
    var keep: std.Io.Writer.Allocating = .init(i.r.a);
    for ([_][]const u8{ "jobs", "config", "prompts", "launchagents" }) |dir| try keepWalk(i, try i.r.path(&.{ i.root, dir }), &keep.writer);
    const shared: Shared = .{ .tree = tree, .target = target, .keep = keep.written(), .all = all, .cwds = cwds };
    var units: std.array_list.Managed(Unit) = .init(i.r.a);
    for (try vcs.directories(i, tree)) |org| {
        const op = (try vcs.canonicalDir(i, tree, try i.r.path(&.{ tree, org }))) orelse continue;
        if (try vcs.primaryCheckout(i, op)) try units.append(.{ .root = op, .legacy_layout = false, .shared = &shared });
        for (try vcs.directories(i, op)) |name| {
            const np = (try vcs.canonicalDir(i, tree, try i.r.path(&.{ op, name }))) orelse continue;
            if (try vcs.primaryCheckout(i, np)) try units.append(.{ .root = np, .legacy_layout = false, .shared = &shared });
            const root = (try vcs.canonicalDir(i, tree, try i.r.path(&.{ np, try std.mem.concat(i.r.a, u8, &.{ name, ".root" }) }))) orelse continue;
            try units.append(.{ .root = root, .legacy_layout = true, .shared = &shared });
        }
    }
    // jj status records a snapshot. Each unit is one repository, and its
    // workspaces stay in one task, so no two tasks write to the same store.
    var result: std.array_list.Managed(V) = .init(i.r.a);
    for (try @import("parallel.zig").map(i, Unit, Found, units.items, unit)) |found| {
        try result.appendSlice(found.rows);
        try errors.appendSlice(found.errors);
    }
    return result.items;
}
