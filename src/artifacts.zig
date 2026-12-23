// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Str = []const u8;
const Instance = @import("instance.zig").Instance;
const eql = std.mem.eql;
const safe = @import("confined.zig");
const Options = @import("cli.zig").Options;
const Item = struct { id: Str, project: Str, source: Str, path: Str, revision: Str, bytes: usize, media: Str, base: ?Str, head: ?Str };
const Claim = struct { worker: Str, task: Str, path: Str, base: ?Str, head: ?Str };
const Source = struct { root: Str, path: Str, source: Str, claim: ?Claim = null };
const Catalog = struct {
    i: Instance,
    o: Options,
    sources: std.array_list.Managed(Source),
    fn add(c: *Catalog, s: Source) !void {
        if (c.sources.items.len >= 500) return c.i.r.fail("invalid: listing exceeds 500 items", .{});
        try c.sources.append(s);
    }
    fn walk(c: *Catalog, source: Str, path: Str, depth: usize) !void {
        const r = c.i.r;
        if (depth > 64) return error.UnsafePath;
        var dir = safe.directory(r, c.i.root, path) catch |err| {
            if (err == error.FileNotFound and depth == 0) return;
            return err;
        };
        defer dir.close(r.io);
        var it = dir.iterate();
        while (try it.next(r.io)) |e| {
            if (!std.unicode.utf8ValidateSlice(e.name)) return error.UnsafePath;
            const child = try r.path(&.{ path, e.name });
            switch (e.kind) {
                .directory => try c.walk(source, child, depth + 1),
                .file => try c.add(.{ .root = c.i.root, .source = source, .path = child }),
                else => return error.UnsafePath,
            }
        }
    }
    fn exports(c: *Catalog, manifest: Str) !void {
        const i = c.i;
        const r = i.r;
        const data = (try safe.document(i, manifest)) orelse return;
        const claims = try std.json.parseFromSliceLeaky(struct { items: []Claim }, r.a, data, .{});
        const receipts = try @import("workers.zig").loadAll(i);
        for (claims.items) |claim| {
            if (c.o.name.len != 0 and !eql(u8, c.o.name, claim.worker)) continue;
            try safe.validate(claim.path);
            if (!std.mem.startsWith(u8, claim.path, ".agents/plans/")) return error.UnsafePath;
            const diff = claim.base != null or claim.head != null;
            if (diff) {
                if (!full(claim.base) or !full(claim.head) or claim.base.?.len != claim.head.?.len or eql(u8, claim.base.?, claim.head.?)) return error.InvalidRevision;
            } else if (!std.mem.endsWith(u8, claim.path, ".md")) return error.UnsafePath;
            for (receipts) |rec| {
                if (!eql(u8, rec.name, claim.worker) or !eql(u8, rec.task_id, claim.task) or !eql(u8, rec.phase, "launched")) continue;
                const source: Source = .{ .root = rec.cwd, .path = claim.path, .source = if (diff) "diff" else "plan", .claim = claim };
                if (c.o.id.len != 0 and !eql(u8, try identifier(i, source), c.o.id)) continue;
                const tree = try @import("vcs.zig").repositoryTree(i);
                if (!std.mem.startsWith(u8, rec.cwd, tree) or rec.cwd.len <= tree.len + 1 or rec.cwd[tree.len] != '/' or !eql(u8, try r.realPath(rec.cwd), rec.cwd)) return error.UnsafePath;
                if (claim.task.len == 0 or claim.task[0] == '-') return error.UnsafePath;
                const issues = try @import("tasks.zig").br(i, &.{ "show", claim.task });
                if (issues.len != 1 or !eql(u8, issues[0].id, claim.task) or !eql(u8, @import("overview.zig").project(issues[0].labels orelse &.{}) orelse "", c.o.project)) return error.UnsafePath;
                try c.add(source);
                break;
            } else if (c.o.name.len != 0) return r.fail("unavailable: worker receipt not found", .{});
        }
    }
};
fn full(id: ?Str) bool {
    const s = id orelse return false;
    if (s.len != 40 and s.len != 64) return false;
    for (s) |ch| if (!std.ascii.isHex(ch)) return false;
    return true;
}
fn identifier(i: Instance, s: Source) !Str {
    return safe.key(i.r, &.{ s.source, s.root, s.path });
}
fn before(_: void, a: Source, b: Source) bool {
    return if (eql(u8, a.source, b.source)) std.mem.lessThan(u8, a.path, b.path) else std.mem.lessThan(u8, a.source, b.source);
}
fn expire(i: Instance, root: std.Io.Dir, revision: Str) !void {
    const io = i.r.io;
    var dir = try root.openDir(io, revision, .{ .follow_symlinks = false, .iterate = true });
    defer dir.close(io);
    var it = dir.iterate();
    const now = std.Io.Clock.real.now(io).toSeconds();
    while (try it.next(io)) |entry| {
        if (entry.kind != .file) continue;
        const stat = try dir.statFile(io, entry.name, .{ .follow_symlinks = false });
        if (now - stat.mtime.toSeconds() >= 86400) try dir.deleteFile(io, entry.name);
    }
    root.deleteDir(io, revision) catch {}; // Only empty revision directories.
}
fn viewer(i: Instance, item: Item, bytes: Str) !?Str {
    const r = i.r;
    if (r.env.get("JEEVES_FORWARDED") != null or r.env.get("SSH_CONNECTION") != null) return null;
    const path = try r.path(&.{ i.base_state, "evidence" });
    try @import("util").files.privateDir(r, path);
    var d = try safe.directory(r, i.base_state, "evidence");
    defer d.close(r.io);
    try d.setPermissions(r.io, .fromMode(0o700));
    var it = d.iterate();
    while (try it.next(r.io)) |e| {
        if (e.name.len != 64 or !full(e.name)) continue;
        if (e.kind == .directory) {
            expire(i, d, e.name) catch {};
        } else if (e.kind == .file) {
            // The old viewer used the revision itself as the filename.
            const stat = d.statFile(r.io, e.name, .{ .follow_symlinks = false }) catch continue;
            if (stat.kind == .file and (eql(u8, e.name, item.revision) or
                std.Io.Clock.real.now(r.io).toSeconds() - stat.mtime.toSeconds() >= 86400))
                d.deleteFile(r.io, e.name) catch {};
        }
    }
    const name = std.fs.path.basename(item.path);
    try safe.validate(name);
    for (name) |ch| if (std.ascii.isControl(ch)) return error.UnsafePath;
    d.createDir(r.io, item.revision, .fromMode(0o700)) catch |err| if (err != error.PathAlreadyExists) return err;
    var dir = try d.openDir(r.io, item.revision, .{ .follow_symlinks = false });
    defer dir.close(r.io);
    var copy = try dir.createFileAtomic(r.io, name, .{ .replace = true, .permissions = .fromMode(0o400) });
    defer copy.deinit(r.io);
    try copy.file.writeStreamingAll(r.io, bytes);
    try copy.replace(r.io);
    return try r.path(&.{ path, item.revision, name });
}
fn verifyDiff(i: Instance, s: Source, bytes: Str) !void {
    const claim = s.claim.?;
    for ([_]Str{ claim.base.?, claim.head.? }) |pin| {
        const kind = try @import("process.zig").command(i.r, s.root, &.{ "git", "--no-replace-objects", "cat-file", "-t", pin });
        if (!eql(u8, std.mem.trim(u8, kind, " \r\n"), "commit")) return error.InvalidRevision;
    }
    const result = try @import("process.zig").captureBounded(i.r, s.root, &.{ "git", "--no-replace-objects", "diff", "--no-ext-diff", "--no-textconv", claim.base.?, claim.head.?, "--" }, 30, .limited(safe.limit));
    if (result.term != .exited or result.term.exited != 0) return error.InvalidRevision;
    const expected = result.stdout;
    if (!eql(u8, bytes, expected)) return i.r.fail("invalid: diff does not match pinned commits", .{});
}
pub fn run(i: Instance, o: Options, out: *std.Io.Writer) !void {
    try @import("reports.zig").validFolder(i.r, o.project);
    if (o.name.len != 0) try @import("workers.zig").validName(i.r, o.name);
    const response = build(i, o) catch |err| {
        if (err == error.Reported or err == error.Usage) return err;
        return i.r.fail("invalid: cannot verify artifact path or content ({s})", .{@errorName(err)});
    };
    try out.writeAll(response);
    try out.writeByte('\n');
}
fn build(i: Instance, o: Options) !Str {
    const r = i.r;
    var c: Catalog = .{ .i = i, .o = o, .sources = .init(r.a) };
    const project = try r.path(&.{ "projects", o.project });
    var dir = try safe.directory(r, i.root, project);
    dir.close(r.io);
    if (o.name.len == 0) {
        for ([_]Str{ "progress.md", "decisions.md" }) |name| {
            const path = try r.path(&.{ project, name });
            if (try safe.document(i, path) != null) try c.add(.{ .root = i.root, .source = "report", .path = path });
        }
    }
    for ([_]Str{ "research", "architecture", "blogpost" }) |source| try c.walk(source, try r.path(&.{ project, source }), 0);
    if (o.name.len != 0 or o.command == .artifact) try c.exports(try r.path(&.{ project, "architecture/evidence.json" }));
    std.mem.sort(Source, c.sources.items, {}, before);
    var items: std.array_list.Managed(Item) = .init(r.a);
    var ids = std.StringHashMap(void).init(r.a);
    for (c.sources.items) |s| {
        const id = try identifier(i, s);
        if ((try ids.getOrPut(id)).found_existing) return error.AmbiguousArtifact;
    }
    for (c.sources.items) |s| {
        const id = try identifier(i, s);
        if (o.command == .artifact and !eql(u8, id, o.id)) continue;
        var arena = std.heap.ArenaAllocator.init(std.heap.smp_allocator);
        defer arena.deinit();
        var temp = r.*;
        temp.a = arena.allocator();
        const bytes = try safe.read(&temp, s.root, s.path);
        if (eql(u8, s.source, "diff")) try verifyDiff(i, s, bytes);
        const binary = !std.unicode.utf8ValidateSlice(bytes) or std.mem.indexOfScalar(u8, bytes, 0) != null;
        const item: Item = .{ .id = id, .project = o.project, .source = s.source, .path = s.path, .revision = try safe.digest(r, bytes), .bytes = bytes.len, .media = if (binary) "application/octet-stream" else "text/plain", .base = if (s.claim) |p| p.base else null, .head = if (s.claim) |p| p.head else null };
        if (o.command == .artifacts) {
            try items.append(item);
            continue;
        }
        if (!eql(u8, item.revision, o.revision)) return r.fail("stale: artifact changed", .{});
        if (o.offset > bytes.len or (!binary and o.offset < bytes.len and bytes[o.offset] & 0xc0 == 0x80)) return r.fail("invalid: offset is not a character boundary", .{});
        var end = @min(bytes.len, o.offset + 65536);
        if (!binary) while (end < bytes.len and bytes[end] & 0xc0 == 0x80) {
            end -= 1;
        };
        const next: ?usize = if (!binary and end < bytes.len) end else null;
        return std.json.Stringify.valueAlloc(r.a, .{ .status = "ok", .schema = 1, .item = item, .offset = o.offset, .text = if (binary) null else bytes[o.offset..end], .next = next, .viewer_path = try viewer(i, item, bytes) }, .{});
    }
    if (o.command == .artifact) return r.fail("stale: artifact no longer available", .{});
    return std.json.Stringify.valueAlloc(r.a, .{ .status = "ok", .schema = 1, .items = items.items }, .{});
}
