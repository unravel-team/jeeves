// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const vcs = @import("vcs.zig");
const inventory = @import("inventory.zig");
const Str = []const u8;
pub const Commit = struct { change_id: Str, commit_id: Str, description: Str, bookmark: Str, id: []const u8, date: []const u8, subject: []const u8, bookmarks: [][]const u8 };
pub const Row = struct { path: Str, vcs: Str = "", head: Str = "", ahead_count: usize = 0, push_command: Str = "", repo: []const u8, @"error": []const u8 = "", remote: bool = false, commits: []Commit = &.{} };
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
fn scan(i: Instance, row: *Row) !void {
    const repo = row.repo;
    var output: []const u8 = "";
    if (try vcs.useJJ(i, repo)) {
        row.vcs = "jj";
        row.push_command = "jj --no-pager git push";
        row.remote = std.mem.trim(u8, try jjRead(i, repo, &.{ "git", "remote", "list" }), " \t\r\n").len > 0;
        const eligible = "::(working_copies() | bookmarks()) ~ empty() ~ root()";
        const rev = if (row.remote) eligible ++ " ~ ::(remote_bookmarks() | remote_tags())" else eligible;
        output = try jjRead(i, repo, &.{ "log", "--no-graph", "-r", rev, "-T", "commit_id ++ \"\\t\" ++ change_id ++ \"\\t\" ++ committer.timestamp().format(\"%Y-%m-%d\") ++ \"\\t\" ++ if(description, description.first_line(), \"(no description)\") ++ \"\\t\" ++ local_bookmarks.map(|b| b.name()).join(\",\") ++ \"\\n\"" });
    } else if (vcs.exists(i, try i.r.path(&.{ repo, ".git" }))) {
        row.vcs = "git";
        row.push_command = "git push";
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
    row.head = try head(i, repo, std.mem.eql(u8, row.vcs, "jj"));
}
pub fn run(i: Instance) ![]Row {
    const tree = try vcs.repositoryTree(i);
    const repos = try repositories(i, tree, try inventory.issues(i));
    const rows = try i.r.a.alloc(Row, repos.len);
    for (repos, rows) |repo, *row| {
        row.* = .{ .repo = repo, .path = repo };
        scan(i, row) catch |err| {
            row.@"error" = vcs.errorText(i, err);
        };
    }
    return rows;
}
fn head(i: Instance, path: Str, jj: bool) !Str {
    return std.mem.trim(u8, if (jj) try jjRead(i, path, &.{ "log", "--no-graph", "-r", "@", "-T", "commit_id" }) else try vcs.gitRead(i, path, &.{ "rev-parse", "HEAD" }), " \r\n");
}
const Result = struct { schema: u8 = 1, status: Str = "ok", path: Str, head: Str, action: Str, summary: Str = "" };
pub fn action(i: Instance, path: Str, expected: Str) !Result {
    for (try repositories(i, try vcs.repositoryTree(i), try inventory.issues(i))) |repo| {
        if (!std.mem.eql(u8, repo, path)) continue;
        for ([_]Str{ "GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_NAMESPACE" }) |key| if (i.r.env.get(key) != null) return i.r.fail("clear {s} before selecting a repository", .{key});
        const jj = try vcs.useJJ(i, path);
        if (!jj and (vcs.exists(i, try i.r.path(&.{ path, ".jj" })) or !vcs.exists(i, try i.r.path(&.{ path, ".git" })))) return i.r.fail("repository unavailable", .{});
        const current = try head(i, path, jj);
        if (expected.len == 0) {
            const argv: []const Str = if (jj) &.{ i.config.tools.jj, "--ignore-working-copy", "--at-op=@", "--color=never", "-R", path, "log", "-n", "8", "-r", "::@", "--stat", "--no-graph" } else &.{ i.config.tools.git, "--no-optional-locks", "-c", "core.fsmonitor=false", "-C", path, "log", "-8", "--oneline", "--stat=100,60,30", "--no-ext-diff", "--no-textconv" };
            const result = try @import("process.zig").captureFor(i.r, i.root, argv, 10, .limited(16388));
            if (result.term != .exited or result.term.exited != 0) return i.r.fail("cannot read commit summary", .{});
            const stat = result.stdout;
            var n = @min(stat.len, 16384);
            while (n < stat.len and n > 0 and stat[n] & 0xc0 == 0x80) n -= 1;
            return .{ .path = path, .head = current, .action = "diff", .summary = stat[0..n] };
        }
        if (!std.mem.eql(u8, expected, current)) return i.r.fail("HEAD changed; refresh local-changes before pushing", .{});
        if (jj) {
            _ = try i.command(i.config.tools.jj, &.{ "--no-pager", "--ignore-working-copy", "-R", path, "git", "push" });
        } else {
            _ = try i.command(i.config.tools.git, &.{ "-C", path, "push" });
        }
        return .{ .path = path, .head = current, .action = "push" };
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
