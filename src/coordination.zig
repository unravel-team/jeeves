// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const Command = @import("cli.zig").Command;
const safe = @import("confined.zig");
const state = @import("util").files;
const Str = []const u8;
const eql = std.mem.eql;
const ledger = ".beads/issues.jsonl";
const Options = struct {
    task: Str = "",
    attempt: u32 = 1,
    message: Str = "chore(home): record coordination updates",
    paths: []const Str = &.{},
};

fn parse(cmd: Command, args: []const Str) !Options {
    var opts: Options = .{};
    if (args.len == 0) return error.Usage;
    if (cmd == .home) {
        if (!eql(u8, args[0], "commit")) return error.Usage;
        opts.paths = args[1..];
        if (args.len >= 3 and eql(u8, args[1], "--message")) {
            opts.message = args[2];
            if (std.mem.trim(u8, opts.message, " \t\r\n").len == 0) return error.Usage;
            opts.paths = args[3..];
        }
        for (opts.paths) |p| if (p.len == 0 or p[0] == '-') return error.Usage;
        return opts;
    }
    if (!eql(u8, args[0], "write")) return error.Usage;
    var stdin = false;
    var attempt = false;
    var n: usize = 1;
    while (n < args.len) : (n += 1) {
        const flag = args[n];
        if (!stdin and eql(u8, flag, "--stdin")) {
            stdin = true;
            continue;
        }
        n += 1;
        if (cmd != .brief or n == args.len) return error.Usage;
        const value = args[n];
        if (opts.task.len == 0 and eql(u8, flag, "--task")) {
            if (value.len == 0 or !std.ascii.isAlphanumeric(value[0])) return error.Usage;
            for (value) |c| if (!std.ascii.isAlphanumeric(c) and c != '.' and c != '-' and c != '_') return error.Usage;
            opts.task = value;
        } else if (!attempt and eql(u8, flag, "--attempt")) {
            attempt = true;
            for (value) |c| if (!std.ascii.isDigit(c)) return error.Usage;
            opts.attempt = try std.fmt.parseInt(u32, value, 10);
            if (opts.attempt == 0) return error.Usage;
        } else return error.Usage;
    }
    if (!stdin or (cmd == .brief and opts.task.len == 0)) return error.Usage;
    return opts;
}

fn handoff(i: Instance) !Str {
    return if (i.deputy.len == 0) "projects/jeeves/handoff.md" else std.fmt.allocPrint(i.r.a, "projects/jeeves/handoff-{s}.md", .{i.deputy});
}

fn write(i: Instance, opts: Options) !Str {
    const r = i.r;
    var buf: [4096]u8 = undefined;
    var reader = std.Io.File.Reader.init(.stdin(), r.io, &buf);
    const bytes = try reader.interface.allocRemaining(r.a, .limited(safe.limit));
    if (std.mem.trim(u8, bytes, " \t\r\n").len == 0 or !std.unicode.utf8ValidateSlice(bytes) or std.mem.indexOfScalar(u8, bytes, 0) != null) return r.fail("expected nonempty UTF-8 text", .{});
    const brief = opts.task.len != 0;
    const root = if (brief) i.base_state else i.root;
    if (brief) try state.privateDir(r, root);
    const relative = if (brief) try std.fmt.allocPrint(r.a, "{s}tasks/{s}/attempt-{d}.md", .{
        if (i.deputy.len == 0) "" else try std.fmt.allocPrint(r.a, "deputies/{s}/", .{i.deputy}), opts.task, opts.attempt,
    }) else try handoff(i);
    var dir = try safe.directory(r, root, "");
    defer dir.close(r.io);
    var parts = std.mem.splitScalar(u8, std.fs.path.dirname(relative).?, '/');
    while (parts.next()) |part| {
        dir.createDir(r.io, part, .fromMode(0o700)) catch |err| if (err != error.PathAlreadyExists) return err;
        const child = try dir.openDir(r.io, part, .{ .follow_symlinks = false, .iterate = true });
        dir.close(r.io);
        dir = child;
    }
    const file = std.fs.path.basename(relative);
    if (dir.statFile(r.io, file, .{ .follow_symlinks = false })) |st| {
        if (st.kind != .file or st.nlink != 1) return error.UnsafePath;
    } else |err| if (err != error.FileNotFound) return err;
    var atomic = try dir.createFileAtomic(r.io, file, .{ .replace = true, .permissions = .fromMode(0o600) });
    defer atomic.deinit(r.io);
    try atomic.file.writeStreamingAll(r.io, bytes);
    try atomic.file.sync(r.io);
    try atomic.replace(r.io);
    try @import("report_store.zig").sync(i, dir);
    return r.path(&.{ root, relative });
}

const Ownership = struct {
    main: bool,
    own_handoff: Str,
    folders: std.StringHashMap(void),

    fn owns(o: Ownership, path: Str) bool {
        safe.validate(path) catch return false;
        if (eql(u8, path, o.own_handoff)) return true;
        if (eql(u8, path, ledger) or eql(u8, path, "projects/INDEX.md")) return o.main;
        var parts = std.mem.splitScalar(u8, path, '/');
        if (!eql(u8, parts.next().?, "projects")) return false;
        const folder = parts.next() orelse return false;
        if (!@import("reports.zig").validName(folder) or o.folders.contains(folder) == o.main) return false;
        const file = parts.next() orelse return false;
        return parts.next() == null and (eql(u8, file, "progress.md") or eql(u8, file, "decisions.md"));
    }
};

// Deletions are changes too. Never follow a link to inspect or export a file.
fn checkFile(i: Instance, path: Str) !void {
    var dir = safe.directory(i.r, i.root, std.fs.path.dirname(path).?) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };
    defer dir.close(i.r.io);
    const st = dir.statFile(i.r.io, std.fs.path.basename(path), .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };
    if (st.kind != .file or st.nlink != 1) return error.UnsafePath;
}

fn commit(i: Instance, opts: Options, out: *std.Io.Writer) !void {
    const r = i.r;
    const held = try state.lock(r, try r.path(&.{ i.base_state, "ownership.lock" }), true);
    defer held.close(r.io);
    const owner: Ownership = .{ .main = i.deputy.len == 0, .own_handoff = try handoff(i), .folders = try @import("projects_watch.zig").ownedProjects(i) };
    for (opts.paths) |path| if (!owner.owns(path)) return r.fail("not an owned coordination file: {s}", .{path});
    const vcs = @import("vcs.zig");
    const jj = vcs.exists(i, try r.path(&.{ i.root, ".jj" }));
    if (!jj and !vcs.exists(i, try r.path(&.{ i.root, ".git" }))) return r.fail("the selected home is not a repository", .{});
    const tools = i.config.tools;
    if (owner.main and selected(opts.paths, ledger) and vcs.exists(i, try r.path(&.{ i.root, ".beads" }))) {
        try checkFile(i, ledger);
        _ = try i.command(tools.br, &.{ "sync", "--flush-only" });
    }
    const records = if (jj) try i.command(tools.jj, &.{ "--no-pager", "diff", "-T", "path.display() ++ \"\\0\"" }) else try i.command(tools.git, &.{ "status", "--porcelain=v1", "-z", "--no-renames", "--untracked-files=all" });
    var paths: std.array_list.Managed(Str) = .init(r.a);
    var added: std.array_list.Managed(Str) = .init(r.a);
    var it = std.mem.tokenizeScalar(u8, records, 0);
    while (it.next()) |record| {
        const path = if (jj) record else if (record.len > 3) record[3..] else return error.InvalidStatus;
        if (!owner.owns(path) or !selected(opts.paths, path)) continue;
        try checkFile(i, path);
        if (!jj and std.mem.startsWith(u8, record, "?? ")) try added.append(path);
        try paths.append(if (jj) try std.mem.concat(r.a, u8, &.{ "root-file:", try std.json.Stringify.valueAlloc(r.a, path, .{}) }) else path);
    }
    if (paths.items.len == 0) return out.writeAll("No owned changes.\n");
    // Stage only new files: --only reads tracked files (including deletions)
    // from the worktree without consuming unrelated staged changes.
    if (!jj and added.items.len > 0) _ = try i.command(tools.git, try std.mem.concat(r.a, Str, &.{ &.{ "--literal-pathspecs", "add", "--" }, added.items }));
    _ = try i.command(if (jj) tools.jj else tools.git, try std.mem.concat(r.a, Str, &.{ if (jj) &.{ "--no-pager", "commit" } else &.{ "--literal-pathspecs", "commit", "--only" }, &.{ "-m", opts.message, "--" }, paths.items }));
    try out.print("Committed {d} owned files.\n", .{paths.items.len});
}
fn selected(paths: []const Str, path: Str) bool {
    for (paths) |p| if (eql(u8, p, path)) return true;
    return paths.len == 0;
}
pub fn run(i: Instance, cmd: Command, args: []const Str, out: *std.Io.Writer) !void {
    const opts = parse(cmd, args) catch return i.r.usage("{s}", .{@import("usage.zig").forCommand(cmd)});
    if (i.r.env.get("JEEVES_WORKER_NAME") != null) return i.r.fail("coordination commands require a manager or deputy", .{});
    if (cmd == .home) return commit(i, opts, out);
    try out.print("{s}\n", .{try write(i, opts)});
}
