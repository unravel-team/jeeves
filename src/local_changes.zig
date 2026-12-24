// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const vcs = @import("vcs.zig");
const inventory = @import("inventory.zig");
const Str = []const u8;
pub const Commit = struct { change_id: Str, commit_id: Str, description: Str, bookmark: Str, id: []const u8, date: []const u8, subject: []const u8, bookmarks: [][]const u8 };
/// The exact push that the board asks the operator to approve. A reason means
/// that the board refuses, and says why. The split repeats every check on this
/// plan before it changes anything.
/// - remote, url: the remote name and its one URL. For Git, the push URL.
/// - bookmark, ref: the local bookmark or branch, and the ref on the remote.
/// - commit: the full ID of the newest commit to send.
/// - local_commit, remote_commit: where the bookmark and the remote ref are now.
/// - head: the revision that must still be `commit`: `@-`, `HEAD` or none.
/// - move: jj only. Move the bookmark from local_commit to commit first.
pub const Push = struct { remote: Str = "", url: Str = "", bookmark: Str = "", ref: Str = "", commit: Str = "", local_commit: Str = "", remote_commit: Str = "", head: Str = "", move: bool = false, count: usize = 0, reason: Str = "Nothing to push." };
pub const Row = struct { path: Str, vcs: Str = "", ahead_count: usize = 0, repo: []const u8, @"error": []const u8 = "", remote: bool = false, commits: []Commit = &.{}, push: Push = .{} };
fn addReferences(i: Instance, tree: []const u8, text: []const u8, roots: *std.StringHashMap(void)) !void {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const value = if (std.mem.startsWith(u8, line, "Project:")) line[8..] else if (std.mem.startsWith(u8, line, "Repository:")) line[11..] else continue;
        const expanded = try std.mem.replaceOwned(u8, i.r.a, value, "~/", try std.mem.concat(i.r.a, u8, &.{ i.r.env.get("HOME") orelse "", "/" }));
        var rest = expanded;
        const prefix = try std.mem.concat(i.r.a, u8, &.{ tree, "/" });
        while (std.mem.indexOf(u8, rest, prefix)) |at| {
            rest = rest[at + prefix.len ..];
            var parts = std.mem.tokenizeAny(u8, rest, "/ \t\r\n`");
            const org = parts.next() orelse continue;
            if (std.mem.eql(u8, org, ".") or std.mem.eql(u8, org, "..")) continue;
            if (try vcs.canonicalDir(i, tree, try i.r.path(&.{ tree, org }))) |p| {
                if (try vcs.primaryCheckout(i, p)) {
                    try roots.put(p, {});
                    continue;
                }
            }
            if (rest.len <= org.len or rest[org.len] != '/') continue;
            const name = parts.next() orelse continue;
            if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) continue;
            if (try vcs.canonicalDir(i, tree, try i.r.path(&.{ tree, org, name }))) |p| {
                if (try vcs.primaryCheckout(i, p)) try roots.put(p, {});
            }
            const candidate = try i.r.path(&.{ tree, org, name, try std.mem.concat(i.r.a, u8, &.{ name, ".root" }) });
            if (try vcs.canonicalDir(i, tree, candidate)) |p| try roots.put(p, {});
        }
    }
}
pub fn repositories(i: Instance, tree: []const u8, all: []inventory.Issue) ![][]const u8 {
    var roots = std.StringHashMap(void).init(i.r.a);
    try roots.put(i.root, {});
    for (all) |item| if (!std.mem.eql(u8, item.status, "closed")) {
        try addReferences(i, tree, item.description, &roots);
    };
    const projects = try i.r.path(&.{ i.root, "projects" });
    const entries = vcs.directories(i, projects) catch |err| switch (err) {
        error.FileNotFound => &.{},
        else => return err,
    };
    for (entries) |name| {
        const path = try i.r.path(&.{ projects, name, "progress.md" });
        if (!vcs.exists(i, path)) continue;
        const resolved = try i.r.realPath(path);
        if (!vcs.contained(i.root, resolved)) return i.r.fail("report outside instance: {s}", .{path});
        try addReferences(i, tree, (try i.r.read(path)).?, &roots);
    }
    const result = try i.r.a.alloc([]const u8, roots.count());
    var it = roots.keyIterator();
    var n: usize = 0;
    while (it.next()) |key| : (n += 1) result[n] = key.*;
    std.mem.sort([]const u8, result, {}, vcs.less);
    return result;
}
fn jjRead(i: Instance, repo: []const u8, args: []const []const u8) ![]const u8 {
    // Pin the current operation so jj cannot merge concurrent operations during a read.
    const pinned = try std.mem.concat(i.r.a, []const u8, &.{ &.{"--at-op=@"}, args });
    return vcs.jjRead(i, repo, pinned) catch |err| {
        if (std.mem.indexOf(u8, i.r.diagnostic orelse "", "The \"@\" expression resolved to more than one operation") != null)
            return i.r.fail("multiple jj operations are current. Run `jj --ignore-working-copy log -r @` in this repository to merge them, then retry.", .{});
        return err;
    };
}
fn refuse(i: Instance, comptime format: Str, args: anytype) !Push {
    return .{ .reason = try std.fmt.allocPrint(i.r.a, format, args) };
}
fn field(parts: *std.mem.SplitIterator(u8, .scalar)) Str {
    return std.mem.trim(u8, parts.next() orelse "", " \r\n");
}
fn gitTry(i: Instance, repo: Str, args: []const Str) Str {
    const text = vcs.gitRead(i, repo, args) catch {
        i.r.diagnostic = null;
        return "";
    };
    return std.mem.trim(u8, text, " \t\r\n");
}
fn plain(name: Str) bool {
    for (name) |c| if (!std.ascii.isAlphanumeric(c) and std.mem.indexOfScalar(u8, "._/+-", c) == null) return false;
    return name.len > 0 and name[0] != '-';
}
/// The one URL that a push to this remote reaches. Git applies pushurl and pushInsteadOf here.
/// For a repository with no .jj directory only.
fn pushUrl(i: Instance, repo: Str, remote: Str) ?Str {
    const url = gitTry(i, repo, &.{ "remote", "get-url", "--push", "--all", remote });
    for (url) |c| if (std.ascii.isControl(c)) return null;
    return if (url.len == 0) null else url;
}
/// Git rewrites a URL that starts with a url.*.insteadOf or pushInsteadOf value. The split
/// gives the approved URL to Git as it is, so no rule may match it.
fn rewritten(i: Instance, repo: Str, url: Str) bool {
    const rules = vcs.gitRead(i, repo, &.{ "config", "--null", "--get-regexp", "^url\\..*\\.(pushinsteadof|insteadof)$" }) catch {
        i.r.diagnostic = null;
        return false;
    };
    // One entry is the key, a line end, the value and a zero byte.
    var entries = std.mem.splitScalar(u8, rules, 0);
    while (entries.next()) |entry| {
        const at = std.mem.indexOfScalar(u8, entry, '\n') orelse continue;
        if (std.mem.startsWith(u8, url, entry[at + 1 ..])) return true;
    }
    return false;
}
/// Move the nearest bookmark to the last finished change and push it. The
/// plan names commits by ID, so the split pushes what the review showed.
fn jjPlan(i: Instance, repo: Str, remotes: Str) !Push {
    var remote: Str = "";
    var url: Str = "";
    var count: usize = 0;
    var names = std.mem.tokenizeScalar(u8, remotes, '\n');
    while (names.next()) |line| : (count += 1) {
        const end = std.mem.indexOfScalar(u8, line, ' ') orelse line.len;
        if (count == 0 or std.mem.eql(u8, line[0..end], "origin")) {
            remote = line[0..end];
            url = std.mem.trim(u8, line[end..], " \t\r");
        }
    }
    if (count > 1 and !std.mem.eql(u8, remote, "origin")) return refuse(i, "Several remotes and none is named origin. Press o to push by hand.", .{});
    if (!plain(remote)) return refuse(i, "Remote {s} has an unusual name. Press o to push by hand.", .{remote});
    var at = std.mem.splitScalar(u8, try jjRead(i, repo, &.{ "log", "--no-graph", "-r", "@", "-T", "empty ++ \"\\t\" ++ if(description, \"d\", \"\") ++ \"\\t\" ++ commit_id ++ \"\\t\" ++ parents.map(|p| p.commit_id()).join(\",\") ++ \"\\n\"" }), '\t');
    const empty = std.mem.eql(u8, field(&at), "true");
    const described = field(&at).len > 0;
    const working = field(&at);
    const parents = field(&at);
    // An empty change with no description is the fresh one after the work.
    const finished = empty and !described and parents.len > 0 and std.mem.indexOfScalar(u8, parents, ',') == null;
    const base = if (finished) parents else working;
    const where: Str = if (finished) "@-" else "@";
    const nearest = std.mem.trim(u8, try jjRead(i, repo, &.{ "log", "--no-graph", "-r", try std.fmt.allocPrint(i.r.a, "heads(::{s} & bookmarks())", .{base}), "-T", "local_bookmarks.map(|b| b.name()).join(\",\") ++ \"\\n\"" }), "\n");
    if (nearest.len == 0) return refuse(i, "No bookmark is on or behind {s}. Press o to set one and push it.", .{where});
    if (std.mem.indexOfAny(u8, nearest, ",\n") != null) {
        const list = try std.mem.replaceOwned(u8, i.r.a, try std.mem.replaceOwned(u8, i.r.a, nearest, "\n", ","), ",", ", ");
        return refuse(i, "Several bookmarks are nearest to {s}: {s}. Press o to push the one you want.", .{ where, list });
    }
    // jj reads a bookmark argument as a pattern. Keep to names with one meaning.
    if (!plain(nearest)) return refuse(i, "Bookmark {s} has an unusual name. Press o to push by hand.", .{nearest});
    var local: Str = "";
    var pushed: ?Str = null;
    var refs = std.mem.tokenizeScalar(u8, try jjRead(i, repo, &.{ "bookmark", "list", "--all-remotes", nearest, "-T", "name ++ \"\\t\" ++ remote ++ \"\\t\" ++ tracked ++ \"\\t\" ++ if(normal_target, normal_target.commit_id()) ++ \"\\n\"" }), '\n');
    while (refs.next()) |line| {
        var parts = std.mem.splitScalar(u8, line, '\t');
        if (!std.mem.eql(u8, field(&parts), nearest)) continue;
        const from = field(&parts);
        const tracked = std.mem.eql(u8, field(&parts), "true");
        if (from.len == 0) local = field(&parts) else if (tracked and std.mem.eql(u8, from, remote)) pushed = field(&parts);
    }
    const there = pushed orelse return refuse(i, "Bookmark {s} is not tracked on {s}. Press o to push it by hand.", .{ nearest, remote });
    if (local.len == 0 or there.len == 0) return refuse(i, "Bookmark {s} is in conflict. Press o to resolve it.", .{nearest});
    if (!finished and std.mem.eql(u8, local, there)) return refuse(i, "The working copy change is not finished. Press o, run jj new, then press g.", .{});
    const target = if (finished) base else local;
    var sent: usize = 0;
    var forward = false;
    var commits = std.mem.tokenizeScalar(u8, try jjRead(i, repo, &.{ "log", "--no-graph", "-r", try std.fmt.allocPrint(i.r.a, "({s}..{s}) | ({s} & ::{s})", .{ there, target, there, target }), "-T", "commit_id ++ \"\\n\"" }), '\n');
    while (commits.next()) |id| {
        if (std.mem.eql(u8, id, there)) forward = true else sent += 1;
    }
    if (!forward) return refuse(i, "Bookmark {s} and {s}@{s} diverged. Press o, fetch and resolve.", .{ nearest, nearest, remote });
    if (sent == 0) return refuse(i, "Bookmark {s} at {s} is already on {s}. The local commits are on other heads. Press o to push them.", .{ nearest, where, remote });
    // The split reads the remote ref with a fetch. A fetch cannot read a separate push URL.
    if (std.mem.indexOf(u8, url, " (push: ") != null) return refuse(i, "Remote {s} has a separate push URL. Press o to push by hand.", .{remote});
    for (url) |c| if (std.ascii.isControl(c)) return refuse(i, "Remote {s} has an unusual URL. Press o to push by hand.", .{remote});
    if (url.len == 0) return refuse(i, "Remote {s} has no URL. Press o to push by hand.", .{remote});
    return .{ .remote = remote, .url = url, .bookmark = nearest, .ref = try std.mem.concat(i.r.a, u8, &.{ "refs/heads/", nearest }), .commit = target, .local_commit = local, .remote_commit = there, .head = if (finished) "@-" else "", .move = !std.mem.eql(u8, local, target), .count = sent, .reason = "" };
}
/// Push the current branch to its upstream, and only there. The plan names the
/// remote and both refs, so no push configuration can widen it.
fn gitPlan(i: Instance, repo: Str) !Push {
    const branch = gitTry(i, repo, &.{ "symbolic-ref", "--short", "-q", "HEAD" });
    if (branch.len == 0) return refuse(i, "HEAD is not on a branch. Press o to push by hand.", .{});
    var up = std.mem.splitScalar(u8, gitTry(i, repo, &.{ "for-each-ref", "--format=%(upstream:remotename)%09%(upstream:remoteref)%09%(upstream)", try std.mem.concat(i.r.a, u8, &.{ "refs/heads/", branch }) }), '\t');
    const remote = field(&up);
    const ref = field(&up);
    const tracking = field(&up);
    if (remote.len == 0 or tracking.len == 0 or !std.mem.startsWith(u8, ref, "refs/heads/")) return refuse(i, "Branch {s} has no upstream. Press o and run git push -u.", .{branch});
    if (!plain(remote) or std.mem.indexOfAny(u8, tracking, "\r\n") != null) return refuse(i, "Branch {s} has an unusual upstream. Press o to push by hand.", .{branch});
    const there = gitTry(i, repo, &.{ "rev-parse", "-q", "--verify", try std.mem.concat(i.r.a, u8, &.{ tracking, "^{commit}" }) });
    const head = gitTry(i, repo, &.{ "rev-parse", "-q", "--verify", "HEAD^{commit}" });
    const upstream = try std.mem.concat(i.r.a, u8, &.{ remote, "/", ref["refs/heads/".len..] });
    if (there.len == 0 or head.len == 0) return refuse(i, "Branch {s} has no upstream commit on {s}. Press o and fetch.", .{ branch, upstream });
    const count = std.fmt.parseInt(usize, gitTry(i, repo, &.{ "rev-list", "--count", try std.mem.concat(i.r.a, u8, &.{ there, "..", head }) }), 10) catch 0;
    if (count == 0) return refuse(i, "Branch {s} has nothing new for {s}. The local commits are on other branches. Press o to push them.", .{ branch, upstream });
    // The push is never a force. Refuse a branch that does not contain its upstream.
    const behind = std.fmt.parseInt(usize, gitTry(i, repo, &.{ "rev-list", "--count", try std.mem.concat(i.r.a, u8, &.{ head, "..", there }) }), 10) catch 1;
    if (behind != 0) return refuse(i, "Branch {s} and {s} diverged. Press o, fetch and resolve.", .{ branch, upstream });
    const url = pushUrl(i, repo, remote) orelse return refuse(i, "Remote {s} has no single push URL. Press o to push by hand.", .{remote});
    if (rewritten(i, repo, url)) return refuse(i, "A url.*.insteadOf or pushInsteadOf rule of Git rewrites {s}. Press o to push by hand.", .{url});
    return .{ .remote = remote, .url = url, .bookmark = branch, .ref = ref, .commit = head, .local_commit = head, .remote_commit = there, .head = "HEAD", .count = count, .reason = "" };
}
fn plan(i: Instance, row: *Row, remotes: Str) !Push {
    if (!row.remote) return refuse(i, "No remote. Press o to add one.", .{});
    if (row.ahead_count == 0) return .{};
    const made = if (std.mem.eql(u8, row.vcs, "jj")) jjPlan(i, row.repo, remotes) else gitPlan(i, row.repo);
    return made catch |err| refuse(i, "Cannot plan a push: {s}", .{vcs.errorText(i, err)});
}
fn scan(i: Instance, row: *Row) !void {
    const repo = row.repo;
    var output: []const u8 = "";
    var remotes: Str = "";
    if (try vcs.useJJ(i, repo)) {
        row.vcs = "jj";
        remotes = std.mem.trim(u8, try jjRead(i, repo, &.{ "git", "remote", "list" }), " \t\r\n");
        row.remote = remotes.len > 0;
        const eligible = "::(working_copies() | bookmarks()) ~ empty() ~ root()";
        const rev = if (row.remote) eligible ++ " ~ ::(remote_bookmarks() | remote_tags())" else eligible;
        output = try jjRead(i, repo, &.{ "log", "--no-graph", "-r", rev, "-T", "commit_id ++ \"\\t\" ++ change_id ++ \"\\t\" ++ committer.timestamp().format(\"%Y-%m-%d\") ++ \"\\t\" ++ if(description, description.first_line(), \"(no description)\") ++ \"\\t\" ++ local_bookmarks.map(|b| b.name()).join(\",\") ++ \"\\n\"" });
    } else if (vcs.exists(i, try i.r.path(&.{ repo, ".jj" }))) {
        // Git commands are for repositories with no .jj directory.
        return i.r.fail("jj repository, but the jj tool is unavailable", .{});
    } else if (vcs.exists(i, try i.r.path(&.{ repo, ".git" }))) {
        row.vcs = "git";
        row.remote = std.mem.trim(u8, try vcs.gitRead(i, repo, &.{"remote"}), " \t\r\n").len > 0;
        var args: std.array_list.Managed([]const u8) = .init(i.r.a);
        try args.appendSlice(&.{ "log", "--format=%H%x09%x09%cs%x09%s%x09%D", "--abbrev=8", "--branches", "HEAD" });
        const worktrees = try vcs.gitRead(i, repo, &.{ "worktree", "list", "--porcelain" });
        var it = std.mem.splitScalar(u8, worktrees, '\n');
        while (it.next()) |line| if (std.mem.startsWith(u8, line, "HEAD ")) {
            try args.append(line[5..]);
        };
        if (row.remote) try args.appendSlice(&.{ "--not", "--remotes" });
        output = try vcs.gitRead(i, repo, args.items);
    } else return i.r.fail("not a jj or Git repository", .{});
    var commits: std.array_list.Managed(Commit) = .init(i.r.a);
    var lines = std.mem.splitScalar(u8, output, '\n');
    while (lines.next()) |line| {
        var parts = std.mem.splitScalar(u8, line, '\t');
        const id = parts.next() orelse continue;
        const change = parts.next() orelse continue;
        const date = parts.next() orelse continue;
        const sep = std.mem.lastIndexOfScalar(u8, parts.rest(), '\t') orelse continue;
        const subject = parts.rest()[0..sep];
        const marks = parts.rest()[sep + 1 ..];
        var names: std.array_list.Managed([]const u8) = .init(i.r.a);
        var mi = std.mem.splitScalar(u8, marks, ',');
        while (mi.next()) |m| {
            var name = std.mem.trim(u8, m, " \t\r\n");
            if (std.mem.startsWith(u8, name, "HEAD -> ")) name = name[8..];
            if (name.len > 0 and !std.mem.eql(u8, name, "HEAD") and !std.mem.startsWith(u8, name, "tag:")) try names.append(name);
        }
        try commits.append(.{ .id = id[0..@min(id.len, 8)], .commit_id = id, .change_id = change, .description = subject, .bookmark = if (names.items.len > 0) names.items[0] else "", .date = date, .subject = subject, .bookmarks = names.items });
    }
    row.commits = commits.items;
    row.ahead_count = commits.items.len;
    row.push = try plan(i, row, remotes);
}
fn scanned(i: Instance, repo: Str) !Row {
    var row: Row = .{ .repo = repo, .path = repo };
    scan(i, &row) catch |err| {
        row.@"error" = vcs.errorText(i, err);
    };
    return row;
}
pub fn run(i: Instance) ![]Row {
    const tree = try vcs.repositoryTree(i);
    // Every scan reads another repository, at a pinned jj operation.
    return @import("parallel.zig").map(i, Str, Row, try repositories(i, tree, try inventory.issues(i)), scanned);
}
const Result = struct { schema: u8 = 1, status: Str = "ok", path: Str, summary: Str };
pub fn diff(i: Instance, path: Str) !Result {
    for (try repositories(i, try vcs.repositoryTree(i), try inventory.issues(i))) |repo| {
        if (!std.mem.eql(u8, repo, path)) continue;
        for ([_]Str{ "GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_NAMESPACE" }) |key| if (i.r.env.get(key) != null) return i.r.fail("clear {s} before selecting a repository", .{key});
        const jj = try vcs.useJJ(i, path);
        if (!jj and (vcs.exists(i, try i.r.path(&.{ path, ".jj" })) or !vcs.exists(i, try i.r.path(&.{ path, ".git" })))) return i.r.fail("repository unavailable", .{});
        const argv: []const Str = if (jj) &.{ i.config.tools.jj, "--ignore-working-copy", "--at-op=@", "--color=never", "-R", path, "log", "-n", "8", "-r", "::@", "--stat", "--no-graph" } else &.{ i.config.tools.git, "--no-optional-locks", "-c", "core.fsmonitor=false", "-C", path, "log", "-8", "--oneline", "--stat=100,60,30", "--no-ext-diff", "--no-textconv" };
        const result = try @import("process.zig").captureFor(i.r, i.root, argv, 10, .limited(16388));
        if (result.term != .exited or result.term.exited != 0) return i.r.fail("cannot read commit summary", .{});
        const stat = result.stdout;
        var n = @min(stat.len, 16384);
        while (n < stat.len and n > 0 and stat[n] & 0xc0 == 0x80) n -= 1;
        return .{ .path = path, .summary = stat[0..n] };
    }
    return i.r.fail("not a tracked repository", .{});
}
fn cell(i: Instance, text: []const u8) ![]const u8 {
    const result = try i.r.a.dupe(u8, text);
    for (result) |*c| switch (c.*) {
        '|' => c.* = '/',
        '\n', '\r' => c.* = ' ',
        else => {},
    };
    return result;
}
pub fn table(i: Instance, rows: []Row, details: bool, out: *std.Io.Writer) !void {
    var pending: std.array_list.Managed(Row) = .init(i.r.a);
    for (rows) |row| if (row.commits.len > 0 or row.@"error".len > 0 or !row.remote) {
        try pending.append(row);
    };
    std.mem.sort(Row, pending.items, {}, struct {
        fn less(_: void, a: Row, b: Row) bool {
            return a.commits.len > b.commits.len;
        }
    }.less);
    const color = i.r.color;
    try color.write(out, .bold, "| Repository | Remote | Unpushed | Oldest | Newest | Local bookmarks | Latest commit |");
    try color.write(out, .dim, "\n|---|---|---:|---|---|---|---|");
    try out.writeByte('\n');
    for (pending.items) |row| {
        if (row.@"error".len > 0) {
            try out.print("| {f} | ? | ? | | | | {f} {s} |\n", .{ color.paint(.cyan, try cell(i, row.repo)), color.paint(.red, "error:"), try cell(i, row.@"error") });
            continue;
        }
        std.mem.sort(Commit, row.commits, {}, struct {
            fn less(_: void, a: Commit, b: Commit) bool {
                return vcs.less({}, a.date, b.date);
            }
        }.less);
        const cs = row.commits;
        var marks = std.StringHashMap(void).init(i.r.a);
        for (cs) |c| for (c.bookmarks) |m| {
            try marks.put(m, {});
        };
        var names: std.array_list.Managed([]const u8) = .init(i.r.a);
        var keys = marks.keyIterator();
        while (keys.next()) |key| try names.append(key.*);
        std.mem.sort([]const u8, names.items, {}, vcs.less);
        try out.print("| {f} | {f} | {d} | {s} | {s} | {s} | {s} |\n", .{ color.paint(.cyan, try cell(i, row.repo)), color.paint(if (row.remote) .plain else .yellow, if (row.remote) "yes" else "**none**"), cs.len, if (cs.len > 0) cs[0].date else "", if (cs.len > 0) cs[cs.len - 1].date else "", try cell(i, try std.mem.join(i.r.a, ", ", names.items)), if (cs.len > 0) try cell(i, cs[cs.len - 1].subject) else "" });
        if (details) for (cs) |c| {
            try out.print("|  | | | {s} | {f} | {s} | {s} |\n", .{ c.date, color.paint(.cyan, c.id), try cell(i, try std.mem.join(i.r.a, ",", c.bookmarks)), try cell(i, c.subject) });
        };
    }
    try out.print("\n{d} of {d} tracked repositories have {f}; {d} are {f}.\n", .{ pending.items.len, rows.len, color.paint(if (pending.items.len > 0) .yellow else .plain, "local-only work"), rows.len - pending.items.len, color.paint(.green, "fully pushed") });
}
