// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const R = @import("runtime.zig").Runtime;
const m = @import("plugin_manifest.zig");
const store = @import("plugin_store.zig");
const Dir = std.Io.Dir;
const eq = m.eq;
const compressed = 64 * 1024 * 1024;
const expanded = 128 * 1024 * 1024;
const Release = struct { repo: []const u8, tag: []const u8, id: []const u8, version: []const u8 };
fn release(src: []const u8) ?Release {
    const at = std.mem.indexOfScalar(u8, src, '@') orelse return null;
    var parts = std.mem.splitScalar(u8, src[0..at], '/');
    for (0..2) |_| {
        const p = parts.next() orelse return null;
        if (!m.path(p)) return null;
    }
    if (parts.next() != null) return null;
    const tag = src[at + 1 ..];
    const split = std.mem.indexOf(u8, tag, "-v") orelse return null;
    const id = tag[0..split];
    const ver = tag[split + 2 ..];
    if (!m.name(id, true) or !m.version(ver)) return null;
    return .{ .repo = src[0..at], .tag = tag, .id = id, .version = ver };
}
fn fetch(r: *R, url: []const u8, limit: usize) ![]const u8 {
    var env = std.process.Environ.Map.init(r.a);
    const result = try @import("child.zig").runCaptured(r.a, r.io, .{ .argv = &.{ "/usr/bin/curl", "-q", "--fail", "--silent", "--location", "--proto", "=https", "--proto-redir", "=https", "--max-time", "90", "--", url }, .environ_map = &env, .stdout_limit = .limited(limit), .stderr_limit = .limited(4096) });
    if (!result.term.success()) return error.ReleaseAssetUnavailable;
    return result.stdout;
}
fn download(r: *R, rel: Release, pin: []const u8, comptime get: anytype) ![]const u8 {
    const base = try std.fmt.allocPrint(r.a, "https://github.com/{s}/releases/download/{s}/", .{ rel.repo, rel.tag });
    const asset = try std.fmt.allocPrint(r.a, "{s}-{s}-darwin_arm64.tar.gz", .{ rel.id, rel.version });
    const sums = try get(r, try std.mem.concat(r.a, u8, &.{ base, "SHA256SUMS" }), m.limit);
    if (!std.mem.endsWith(u8, sums, "\n")) return error.InvalidSHA256SUMS;
    var lines = std.mem.splitScalar(u8, sums[0 .. sums.len - 1], '\n');
    var found = false;
    while (lines.next()) |line| {
        if (line.len <= 66 or !store.digest(line[0..64]) or !eq(line[64..66], "  ") or !m.path(line[66..]) or std.mem.indexOfScalar(u8, line[66..], '/') != null) return error.InvalidSHA256SUMS;
        if (eq(line[66..], asset)) {
            if (found or !eq(line[0..64], pin)) return error.ReleasePinMismatch;
            found = true;
        }
    }
    if (!found) return error.ReleaseAssetUnavailable;
    return get(r, try std.mem.concat(r.a, u8, &.{ base, asset }), compressed);
}
test "release locator selects the pinned platform asset from published checksums" {
    const fixture = struct {
        const base = "https://github.com/example/packages/releases/download/sample-v1.2.3/";
        const asset = "sample-1.2.3-darwin_arm64.tar.gz";
        const pin = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
        fn read(_: *R, url: []const u8, _: usize) ![]const u8 {
            if (eq(url, base ++ "SHA256SUMS")) return pin ++ "  " ++ asset ++ "\n";
            if (eq(url, base ++ asset)) return "archive bytes";
            return error.UnexpectedReleaseURL;
        }
    };
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var env = std.process.Environ.Map.init(arena.allocator());
    var r = R{ .a = arena.allocator(), .io = std.testing.io, .env = &env };
    const rel = release("example/packages@sample-v1.2.3").?;
    try std.testing.expectEqualStrings("archive bytes", try download(&r, rel, fixture.pin, fixture.read));
    try std.testing.expectError(error.ReleasePinMismatch, download(&r, rel, "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", fixture.read));
}
const Node = struct { path: []const u8, directory: bool, explicit: bool, data: []const u8 = "", executable: bool = false };
const Nodes = std.StringArrayHashMapUnmanaged(Node);
/// Bound physical headers (including metadata hidden by std.tar.Iterator) before
/// the iterator rounds an untrusted size to its next 512-byte boundary.
fn framing(raw: []const u8) !void {
    var pos: usize = 0;
    var count: usize = 0;
    while (raw.len - pos >= 512) {
        const h = raw[pos..][0..512];
        pos += 512;
        if (std.mem.allEqual(u8, h, 0)) {
            if (raw.len - pos < 512 or !std.mem.allEqual(u8, raw[pos..], 0)) return error.InvalidTarEnd;
            return;
        }
        count += 1;
        if (count > 4096) return error.ArchiveLimit;
        const field = std.mem.trim(u8, h[124..136], " \x00");
        const n = if (field.len == 0) 0 else try std.fmt.parseInt(usize, field, 8);
        if (n > expanded or std.mem.alignForward(usize, n, 512) > raw.len - pos) return error.ArchiveLimit;
        if (h[156] == 'x' or h[156] == 'g') {
            var attrs = raw[pos..][0..n];
            while (attrs.len != 0) {
                const sp = std.mem.indexOfScalar(u8, attrs, ' ') orelse return error.InvalidTarAttribute;
                const len = try std.fmt.parseInt(usize, attrs[0..sp], 10);
                if (len <= sp + 1 or len > attrs.len) return error.InvalidTarAttribute;
                const attr = attrs[sp + 1 .. len];
                if (std.mem.startsWith(u8, attr, "size=")) return error.UnsupportedTarSizeOverride;
                attrs = attrs[len..];
            }
        }
        pos += std.mem.alignForward(usize, n, 512);
    }
    return error.InvalidTarEnd;
}
fn contents(r: *R, bytes: []const u8) !Nodes {
    var input: std.Io.Reader = .fixed(bytes);
    const flate = std.compress.flate;
    var window: [flate.max_window_len]u8 = undefined;
    var gz = flate.Decompress.init(&input, .gzip, &window);
    const raw = try gz.reader.allocRemaining(r.a, .limited(expanded));
    if (input.bufferedLen() != 0) return error.TrailingArchiveData;
    if (gz.container_metadata.gzip.crc != std.hash.Crc32.hash(raw) or gz.container_metadata.gzip.count != raw.len) return error.InvalidGzipFooter;
    try framing(raw);
    var reader: std.Io.Reader = .fixed(raw);
    var name: [1026]u8 = undefined;
    var link: [1026]u8 = undefined;
    var it = std.tar.Iterator.init(&reader, .{ .file_name_buffer = &name, .link_name_buffer = &link });
    var nodes: Nodes = .empty;
    var count: usize = 0;
    while (try it.next()) |f| {
        count += 1;
        if (count > 4096 or f.size > expanded) return error.ArchiveLimit;
        const dir = f.kind == .directory;
        if (f.kind != .file and !dir or f.link_name.len != 0 or (dir and f.size != 0)) return r.fail("archive member {s}: expected a regular file or directory", .{f.name});
        if (dir and (eq(f.name, ".") or eq(f.name, "./"))) continue;
        const normalized = if (std.mem.startsWith(u8, f.name, "./")) f.name[2..] else f.name;
        const p = if (dir and std.mem.endsWith(u8, normalized, "/")) normalized[0 .. normalized.len - 1] else normalized;
        if (!m.path(p)) return r.fail("archive member {s}: invalid package path", .{f.name});
        var end: usize = 0;
        while (end < p.len) {
            end = std.mem.indexOfScalarPos(u8, p, end + 1, '/') orelse p.len;
            const prefix = p[0..end];
            const last = end == p.len;
            var scratch: [1024]u8 = undefined;
            const key = std.ascii.lowerString(&scratch, prefix);
            const res = try nodes.getOrPut(r.a, key);
            if (!res.found_existing) res.key_ptr.* = try r.a.dupe(u8, key);
            if (nodes.count() > 4096) return error.ArchiveLimit;
            if (res.found_existing) {
                if (!eq(res.value_ptr.path, prefix) or !res.value_ptr.directory or (last and (!dir or res.value_ptr.explicit))) return r.fail("archive member {s}: path conflicts with {s}", .{ f.name, res.value_ptr.path });
                if (last) res.value_ptr.explicit = true;
            } else res.value_ptr.* = .{ .path = try r.a.dupe(u8, prefix), .explicit = last, .directory = !last or dir };
            if (last and !dir) {
                res.value_ptr.executable = f.mode & 0o111 != 0;
                res.value_ptr.data = try reader.take(@intCast(f.size));
                it.unread_file_bytes = 0;
            }
        }
    }
    if (!std.mem.allEqual(u8, reader.buffered(), 0)) return error.TrailingArchiveData;
    return nodes;
}
fn writeTree(r: *R, d: Dir, nodes: Nodes) !void {
    for (nodes.values()) |n| {
        if (n.directory) {
            try d.createDir(r.io, n.path, .fromMode(0o700));
        } else try d.writeFile(r.io, .{ .sub_path = n.path, .data = n.data, .flags = .{ .exclusive = true, .permissions = .fromMode(if (n.executable) @as(u16, 0o700) else @as(u16, 0o600)) } });
    }
}
fn sameTree(r: *R, d: Dir, nodes: Nodes) !void {
    var walk = try d.walk(r.a);
    defer walk.deinit();
    var count: usize = 0;
    while (try walk.next(r.io)) |e| {
        const n = nodes.get(try std.ascii.allocLowerString(r.a, e.path)) orelse return error.ExistingTreeDiffers;
        if (!eq(n.path, e.path) or e.kind != (if (n.directory) std.Io.File.Kind.directory else .file)) return error.ExistingTreeDiffers;
        if (!n.directory) {
            const f = try m.file(r, d, n.path);
            defer f.close(r.io);
            const st = try f.stat(r.io);
            if (st.size != n.data.len or (st.permissions.toMode() & 0o111 != 0) != n.executable) return error.ExistingTreeDiffers;
            var buf: [4096]u8 = undefined;
            var reader = f.reader(r.io, &buf);
            var off: usize = 0;
            while (off < n.data.len) {
                const end = @min(n.data.len, off + buf.len);
                if (!eq(n.data[off..end], try reader.interface.take(end - off))) return error.ExistingTreeDiffers;
                off = end;
            }
        }
        count += 1;
    }
    if (count != nodes.count()) return error.ExistingTreeDiffers;
}
pub fn register(r: *R, home: ?[]const u8, source: []const u8, pin: []const u8, upgrade: ?[]const u8) !store.Receipt {
    if (!store.digest(pin)) return r.usage("--sha256 requires 64 lowercase hexadecimal digits", .{});
    const rel = release(source);
    const src = if (rel != null) source else try r.realPath(source);
    const bytes = if (rel) |v| try download(r, v, pin, fetch) else try Dir.cwd().readFileAlloc(r.io, src, r.a, .limited(compressed));
    if (!eq(&@import("skills.zig").hash(bytes), pin)) return error.ArchivePinMismatch;
    const nodes = try contents(r, bytes);
    const header = nodes.get("plugin.json") orelse return error.MissingManifest;
    if (!eq(header.path, "plugin.json") or header.directory) return error.MissingManifest;
    const v = try m.parse(r, header.data);
    const id = m.str(v, "id");
    const version = m.str(v, "version");
    if (rel) |release_info| if (!eq(id, release_info.id) or !eq(version, release_info.version)) return error.ReleaseIdentityMismatch;
    if (upgrade) |wanted| if (!eq(id, wanted)) return error.UpgradeIdentityMismatch;
    var s = try store.Store.open(r, home, true);
    defer s.close();
    const lock = try s.lock(id);
    defer lock.close(r.io);
    const old = try s.get(id);
    var previous: ?[]const u8 = null;
    if (upgrade != null) {
        if (old == null or !old.?.active) return r.fail("no active installation to upgrade", .{});
        if (old.?.digest == null) return r.fail("cannot upgrade a development link", .{});
        if (rel) |next| if (release(old.?.source)) |prior| {
            if (!eq(prior.repo, next.repo)) return r.fail("release repository differs from the installed release", .{});
        };
        if (!m.newer(version, old.?.version)) return r.fail("version {s} must be higher than installed version {s}", .{ version, old.?.version });
        previous = old.?.digest;
    } else if (old != null and old.?.active) return error.PluginAlreadyActive;
    var random: [16]u8 = undefined;
    try r.io.randomSecure(&random);
    const stage = try std.fmt.allocPrint(r.a, ".stage-{x}", .{&random});
    try s.dir.createDir(r.io, stage, .fromMode(0o700));
    defer s.dir.deleteTree(r.io, stage) catch {};
    var d = try store.sub(r, s.dir, stage, false);
    defer d.close(r.io);
    try writeTree(r, d, nodes);
    _ = try m.load(r, d);
    const rc = store.Receipt{ .id = id, .operation = if (upgrade != null) .upgrade else .install, .version = version, .source = src, .root = try r.path(&.{ s.root, id, pin }), .digest = pin, .previous_digest = previous };
    var files: std.ArrayList([]const u8) = .empty;
    for (nodes.values()) |n| try files.append(r.a, n.path);
    try @import("plugins.zig").confirm(r, .{ .receipt = rc, .previous = old, .files = files.items, .manifest = v });
    var parent = try store.sub(r, s.dir, id, true);
    defer parent.close(r.io);
    s.dir.renamePreserve(stage, parent, pin, r.io) catch |err| switch (err) {
        error.PathAlreadyExists => {
            var existing = try store.sub(r, parent, pin, false);
            defer existing.close(r.io);
            try sameTree(r, existing, nodes);
        },
        else => return err,
    };
    try s.save(rc);
    return rc;
}
