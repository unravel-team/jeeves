// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const inventory = @import("inventory.zig");
const vcs = @import("vcs.zig");
const parallel = @import("parallel.zig");
const V = std.json.Value;
pub fn value(i: Instance, v: anytype) !V {
    const bytes = try std.json.Stringify.valueAlloc(i.r.a, v, .{});
    return (try std.json.parseFromSlice(V, i.r.a, bytes, .{ .allocate = .alloc_always })).value;
}
pub fn put(i: Instance, row: *V, key: []const u8, v: anytype) !void {
    try row.object.put(i.r.a, key, try value(i, v));
}
fn refs(i: Instance, row: *V, path: []const u8, keep: []const u8, all: []inventory.Issue) !void {
    try put(i, row, "open_beads", try inventory.references(i, all, null, &.{path}, true));
    try put(i, row, "kept_by_jeeves_config", std.mem.indexOf(u8, keep, path) != null);
}
/// The last field of each row. The caller reads the tabs while `run` probes.
pub fn markTabs(i: Instance, rows: []V, cwds: []const []const u8) !void {
    for (rows) |*row| {
        if (row.object.contains("in_use_by_tab")) continue;
        var used = false;
        for (cwds) |cwd| {
            if (vcs.contained(row.object.get("path").?.string, cwd)) used = true;
        }
        try put(i, row, "in_use_by_tab", used);
    }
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
// A topic bookmark does not mean the work reached main.
const unlanded_set = "(::{s} ~ ::(trunk() | bookmarks(exact:\"main\"))) ~ empty()";
const commit_line = "change_id.short() ++ \" \" ++ description.first_line() ++ \"\\n\"";
pub fn unlanded(i: Instance, path: Str, revision: Str) !Str {
    return vcs.jjRead(i, path, &.{ "log", "--no-graph", "-r", try std.fmt.allocPrint(i.r.a, unlanded_set, .{revision}), "-T", commit_line });
}
const Probe = struct { commits: Str, tracked: Str };
/// The unlanded commits and the tracked files of `@` from one jj process.
/// A file line starts with a tab. A commit line starts with its change ID.
/// A file name that holds a newline adds a commit line, so the row reads unlanded, never landed.
fn commitsAndFiles(i: Instance, path: Str) !Probe {
    const set = try std.fmt.allocPrint(i.r.a, unlanded_set, .{"@"});
    const template = try std.mem.concat(i.r.a, u8, &.{ "if(current_working_copy, self.files().map(|f| \"\\t\" ++ f.path() ++ \"\\n\").join(\"\")) ++ if(!current_working_copy || self.contained_in('", set, "'), ", commit_line, ")" });
    const text = try vcs.jjRead(i, path, &.{ "log", "--no-graph", "-r", try std.mem.concat(i.r.a, u8, &.{ "@ | (", set, ")" }), "-T", template });
    var commits: std.Io.Writer.Allocating = .init(i.r.a);
    var tracked: std.Io.Writer.Allocating = .init(i.r.a);
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (lines.peek() == null and line.len == 0) break;
        const file = line.len > 0 and line[0] == '\t';
        const out = if (file) &tracked.writer else &commits.writer;
        try out.writeAll(line[@intFromBool(file)..]);
        try out.writeByte('\n');
    }
    return .{ .commits = commits.written(), .tracked = tracked.written() };
}

/// jj status records a snapshot in the repository that all its workspaces share.
/// Two snapshots at once leave two current operations, and `--at-op=@` readers
/// then fail. The caller runs one at a time in a repository. Everything else only reads.
fn jjStatus(i: Instance, path: Str) Status {
    const text = i.command(i.config.tools.jj, &.{ "--color=never", "-R", path, "status" }) catch |err| return .{ .failed = vcs.errorText(i, err) };
    return .{ .clean = std.mem.startsWith(u8, text, "The working copy has no changes") };
}
const Status = union(enum) { clean: bool, failed: Str };
/// `status` is the jj status of `path`, read before this call.
fn inspect(i: Instance, row: *V, root: Str, path: []const u8, head: []const u8, status: ?Status, errors: *std.array_list.Managed([]const u8)) !void {
    const jj = status != null;
    const state: Status = status orelse if (vcs.gitRead(i, path, &.{ "status", "--porcelain=v1", "--untracked-files=all" })) |s| .{ .clean = s.len == 0 } else |err| .{ .failed = vcs.errorText(i, err) };
    if (state == .failed) {
        try errors.append(state.failed);
        try put(i, row, "error", state.failed);
    }
    try put(i, row, "clean", state == .clean and state.clean);
    // If the joint read fails, the two plain reads report each failure as before.
    const both: ?Probe = if (jj) commitsAndFiles(i, path) catch blk: {
        i.r.diagnostic = null;
        break :blk null;
    } else null;
    const commits = (if (both) |b| b.commits else if (jj) unlanded(i, path, "@") else vcs.gitRead(i, root, &.{ "log", "--format=%h %s", head, "--not", "HEAD", "--remotes" })) catch |err| blk: {
        try appendError(i, row, "unlanded_commits", err, errors);
        break :blk null;
    };
    if (commits) |text| try put(i, row, "unlanded_commits", try vcs.lines(i, text));
    const tracked = (if (both) |b| b.tracked else if (jj) vcs.jjRead(i, path, &.{ "file", "list", "-r", "@", "-T", "path ++ \"\\n\"" }) else vcs.gitRead(i, path, &.{ "ls-files", "-z" })) catch |err| blk: {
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
    try inspect(i, &row, path, path, "", jjStatus(i, path), &errors);
    if (errors.items.len != 0) return i.r.fail("cannot verify workspace: {s}", .{errors.items[0]});
    if (!row.object.get("clean").?.bool) return i.r.fail("uncommitted edits", .{});
    if (row.object.get("unlanded_commits").?.array.items.len != 0) return i.r.fail("unlanded commits", .{});
}

const Shared = struct { tree: Str, target: ?Str, keep: Str, all: []inventory.Issue, memo: ?*Memo = null };
const Memo = @import("listing_memo.zig").Memo;
const Found = struct { rows: []V, errors: []Str };
const Repo = struct { root: Str, jj: bool, pointer: Str = "", shared: *const Shared };
const Listed = struct { name: Str, path: Str, head: Str, branch: Str, locked: ?Str, prunable: ?Str, exists: bool, status: ?Status = null };
/// One entry of a repository, in listing order. `row` and `failure` need no probe.
const Check = struct {
    repo: *Repo,
    what: union(enum) { row: V, failure: Str, listed: Listed, sibling: Str },
    /// A jj workspace that exists. Its probe reads the snapshot that jj status records.
    fn snapshots(c: Check) bool {
        return c.what == .listed and c.what.listed.exists and c.repo.jj;
    }
};
fn check(i: Instance, c: Check) !Found {
    var errors: std.array_list.Managed(Str) = .init(i.r.a);
    const repo = c.repo;
    const shared = repo.shared;
    const row = switch (c.what) {
        .row => |ready| return .{ .rows = try i.r.a.dupe(V, &.{ready}), .errors = &.{} },
        .failure => |message| return .{ .rows = &.{}, .errors = try i.r.a.dupe(Str, &.{message}) },
        .listed => |w| blk: {
            var row = try value(i, .{ .repo = repo.root, .name = w.name, .path = w.path, .exists = w.exists });
            if (!repo.jj) try put(i, &row, "branch", w.branch);
            if (w.locked) |v| try put(i, &row, "locked", v);
            if (w.prunable) |v| try put(i, &row, "prunable", v);
            if (w.exists) try inspect(i, &row, repo.root, w.path, w.head, w.status, &errors);
            try refs(i, &row, w.path, shared.keep, shared.all);
            break :blk row;
        },
        .sibling => |path| blk: {
            const contents = vcs.directories(i, path) catch |err| dirs: {
                try errors.append(vcs.errorText(i, err));
                break :dirs null;
            };
            var row = try value(i, .{ .repo = repo.root, .name = @as(?[]const u8, null), .path = path, .exists = true, .not_a_workspace = true, .empty_dir = if (contents) |entries| entries.len == 0 else false });
            if (repo.jj) {
                const p = try pointer(i, path);
                const empty = row.object.get("empty_dir").?.bool;
                const forgotten = std.mem.eql(u8, p, repo.pointer) or empty;
                try put(i, &row, "forgotten_workspace", forgotten);
                if (forgotten) {
                    const state = if (empty) .clean else forgottenState(i, repo.root, path) catch |err| state: {
                        try appendError(i, &row, "error", err, &errors);
                        break :state .dirty;
                    };
                    try put(i, &row, "clean", state != .dirty);
                    try put(i, &row, "forgotten_unlanded", state == .unlanded);
                }
                try put(i, &row, "other_repo", if (p.len > 0 and !std.mem.eql(u8, p, repo.pointer)) std.fs.path.dirname(std.fs.path.dirname(p).?) else null);
            }
            try refs(i, &row, path, shared.keep, shared.all);
            break :blk row;
        },
    };
    return .{ .rows = try i.r.a.dupe(V, &.{row}), .errors = errors.items };
}
const Listing = struct { checks: []Check = &.{}, errors: []Str = &.{} };
/// Lists what one repository holds. Cheap path checks decide what to probe.
fn repository(i: Instance, u: Unit) !Listing {
    const root = u.root;
    const shared = u.shared;
    const tree = shared.tree;
    const target = shared.target;
    const jj = try vcs.useJJ(i, root);
    if (!jj and !vcs.exists(i, try i.r.path(&.{ root, ".git" }))) return .{};
    const listing = (if (jj) (if (shared.memo) |memo| memo.workspaceList(i, root, workspaceList) else workspaceList(i, root)) else vcs.gitRead(i, root, &.{ "worktree", "list", "--porcelain", "-z" })) catch |err| {
        const message = vcs.errorText(i, err);
        return .{ .errors = try i.r.a.dupe(Str, &.{if (jj) try std.fmt.allocPrint(i.r.a, "jj workspace list in {s}: {s}", .{ root, message }) else message}) };
    };
    const repo = try i.r.a.create(Repo);
    repo.* = .{ .root = root, .jj = jj, .shared = shared };
    var checks: std.array_list.Managed(Check) = .init(i.r.a);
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
                try checks.append(.{ .repo = repo, .what = .{ .failure = try std.mem.concat(i.r.a, u8, &.{ "invalid jj workspace list in ", root }) } });
                continue;
            };
            name = record[0..at];
            path = record[at + 1 ..];
            if (path.len == 0) path = try missingRoot(i, root, name);
            if (path.len == 0) {
                try checks.append(.{ .repo = repo, .what = .{ .row = try value(i, .{ .repo = root, .name = name, .path = @as(?[]const u8, null), .exists = false, .open_beads = @as([]inventory.Issue, &.{}), .kept_by_jeeves_config = false, .in_use_by_tab = false }) } });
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
            try checks.append(.{ .repo = repo, .what = .{ .failure = try std.mem.concat(i.r.a, u8, &.{ if (jj) "workspace outside repositories.root: " else "worktree outside repositories.root: ", path }) } });
            continue;
        }
        try checks.append(.{ .repo = repo, .what = .{ .listed = .{ .name = name, .path = path, .head = head, .branch = branch, .locked = locked, .prunable = prunable, .exists = (try vcs.canonicalDir(i, tree, path)) != null } } });
    }
    // An empty listing is not evidence that the sibling was forgotten.
    if (u.legacy_layout and jj and std.mem.trim(u8, listing, " \r\n\t").len == 0) {
        try checks.append(.{ .repo = repo, .what = .{ .failure = "empty jj workspace list" } });
    } else if (u.legacy_layout) {
        const parent = std.fs.path.dirname(root).?;
        const base = std.fs.path.basename(root);
        const prefix = try std.mem.concat(i.r.a, u8, &.{ base[0 .. base.len - 5], "." });
        repo.pointer = try @import("instance.zig").canonicalFuture(i.r, try i.r.path(&.{ root, ".jj/repo" }));
        for (try vcs.directories(i, parent)) |entry| {
            if (!std.mem.startsWith(u8, entry, prefix) or entry.len == prefix.len) continue;
            const candidate = try i.r.path(&.{ parent, entry });
            if (target) |id| if (!std.mem.eql(u8, candidate, id)) continue;
            const path = (try vcs.canonicalDir(i, tree, candidate)) orelse continue;
            if (!std.mem.eql(u8, path, candidate)) continue;
            if (registered.contains(path)) continue;
            try checks.append(.{ .repo = repo, .what = .{ .sibling = path } });
        }
    }
    return .{ .checks = checks.items };
}
const Unit = struct { root: Str, legacy_layout: bool, shared: *const Shared, listing: Listing = .{}, found: []Found = &.{} };
const At = struct { unit: *Unit, n: usize };
const Job = union(enum) { list: *Unit, snapshot: At, check: At };
/// A listing adds the probes of its repository. They start while other listings still wait.
/// jj status runs one workspace at a time in a repository: each snapshot adds the next one.
fn work(i: Instance, job: Job, queue: *parallel.Jobs(Job)) !void {
    switch (job) {
        .list => |unit| {
            unit.listing = try repository(i, unit.*);
            unit.found = try i.r.a.alloc(Found, unit.listing.checks.len);
            var chained = false;
            for (unit.listing.checks, 0..) |c, n| {
                if (!c.snapshots()) try queue.add(.{ .check = .{ .unit = unit, .n = n } }) else if (!chained) try queue.add(.{ .snapshot = .{ .unit = unit, .n = n } });
                chained = chained or c.snapshots();
            }
        },
        .snapshot => |at| {
            const checks = at.unit.listing.checks;
            checks[at.n].what.listed.status = jjStatus(i, checks[at.n].what.listed.path);
            // The read-only half of this workspace can now see its snapshot.
            try queue.add(.{ .check = at });
            for (checks[at.n + 1 ..], at.n + 1..) |c, n| if (c.snapshots()) return queue.add(.{ .snapshot = .{ .unit = at.unit, .n = n } });
        },
        .check => |at| at.unit.found[at.n] = try check(i, at.unit.listing.checks[at.n]),
    }
}
/// Rows lack `in_use_by_tab` until markTabs.
pub fn run(i: Instance, tree: []const u8, all: []inventory.Issue, errors: *std.array_list.Managed([]const u8), target: ?Str) ![]V {
    var keep: std.Io.Writer.Allocating = .init(i.r.a);
    for ([_][]const u8{ "jobs", "config", "prompts", "launchagents" }) |dir| try keepWalk(i, try i.r.path(&.{ i.root, dir }), &keep.writer);
    // An action reads its one target from jj. The full inventory can reuse the lists.
    var memo: ?Memo = if (target == null) try Memo.load(i) else null;
    const shared: Shared = .{ .tree = tree, .target = target, .keep = keep.written(), .all = all, .memo = if (memo) |*m| m else null };
    var units: std.array_list.Managed(Unit) = .init(i.r.a);
    // A source root that does not exist yet holds no repositories.
    const orgs = vcs.directories(i, tree) catch |err| switch (err) {
        error.FileNotFound => &.{},
        else => return err,
    };
    for (orgs) |org| {
        const op = (try vcs.canonicalDir(i, tree, try i.r.path(&.{ tree, org }))) orelse continue;
        if (try vcs.primaryCheckout(i, op)) try units.append(.{ .root = op, .legacy_layout = false, .shared = &shared });
        for (try vcs.directories(i, op)) |name| {
            const np = (try vcs.canonicalDir(i, tree, try i.r.path(&.{ op, name }))) orelse continue;
            if (try vcs.primaryCheckout(i, np)) try units.append(.{ .root = np, .legacy_layout = false, .shared = &shared });
            const root = (try vcs.canonicalDir(i, tree, try i.r.path(&.{ np, try std.mem.concat(i.r.a, u8, &.{ name, ".root" }) }))) orelse continue;
            try units.append(.{ .root = root, .legacy_layout = true, .shared = &shared });
        }
    }
    const jobs = try i.r.a.alloc(Job, units.items.len);
    for (units.items, jobs) |*unit, *job| job.* = .{ .list = unit };
    try parallel.run(i, Job, jobs, work);
    if (memo) |*m| m.save(i);
    var result: std.array_list.Managed(V) = .init(i.r.a);
    for (units.items) |unit| {
        try errors.appendSlice(unit.listing.errors);
        for (unit.found) |one| {
            try result.appendSlice(one.rows);
            try errors.appendSlice(one.errors);
        }
    }
    return result.items;
}
