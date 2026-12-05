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
const markets = @import("plugin_marketplace.zig");
const sources = @import("plugin_source.zig");
const releases = @import("plugin_release.zig");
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
fn contents(r: *R, bytes: []const u8, wrapped: bool) !Nodes {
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
    var wrapper: ?[]const u8 = null;
    var count: usize = 0;
    while (try it.next()) |f| {
        count += 1;
        if (count > 4096 or f.size > expanded) return error.ArchiveLimit;
        if (!std.unicode.utf8ValidateSlice(f.name)) return r.fail("archive member name contains non-UTF-8 bytes (hex: {x})", .{f.name});
        const dir = f.kind == .directory;
        if (f.kind != .file and !dir or f.link_name.len != 0 or (dir and f.size != 0)) return r.fail("archive member {s}: expected a regular file or directory", .{f.name});
        if (dir and (eq(f.name, ".") or eq(f.name, "./"))) continue;
        const normalized = if (std.mem.startsWith(u8, f.name, "./")) f.name[2..] else f.name;
        const full = if (dir and std.mem.endsWith(u8, normalized, "/")) normalized[0 .. normalized.len - 1] else normalized;
        if (!m.path(full)) return r.fail("archive member {s}: invalid package path", .{f.name});
        const p = if (wrapped) blk: {
            const cut = std.mem.indexOfScalar(u8, full, '/') orelse full.len;
            if (wrapper) |w| {
                if (!eq(w, full[0..cut])) return error.InvalidSnapshotWrapper;
            } else wrapper = try r.a.dupe(u8, full[0..cut]);
            if (cut == full.len) {
                if (!dir) return error.InvalidSnapshotWrapper;
                continue;
            }
            break :blk full[cut + 1 ..];
        } else full;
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
fn localNodes(r: *R, d: Dir, prefix: []const u8, result: *Nodes, total: *usize) anyerror!void {
    var it = d.iterate();
    while (try it.next(r.io)) |item| {
        if (eq(item.name, ".git") or eq(item.name, ".jj")) continue;
        const p = if (prefix.len == 0) try r.a.dupe(u8, item.name) else try r.path(&.{ prefix, item.name });
        if (!m.path(p) or result.count() >= 4096) return error.InvalidCatalogPath;
        const key = try std.ascii.allocLowerString(r.a, p);
        if (result.contains(key)) return error.CatalogPathCollision;
        var n = Node{ .path = p, .explicit = true, .directory = item.kind == .directory };
        if (n.directory) {
            try result.put(r.a, key, n);
            var next = try d.openDir(r.io, item.name, .{ .iterate = true, .follow_symlinks = false });
            defer next.close(r.io);
            try localNodes(r, next, p, result, total);
        } else {
            if (item.kind != .file) return error.NotRegularPluginFile;
            const f = try m.file(r, d, item.name);
            defer f.close(r.io);
            n.executable = (try f.stat(r.io)).permissions.toMode() & 0o111 != 0;
            var buf: [4096]u8 = undefined;
            var rd = f.reader(r.io, &buf);
            n.data = try rd.interface.allocRemaining(r.a, .limited(expanded - total.*));
            total.* += n.data.len;
            try result.put(r.a, key, n);
        }
    }
}
fn treePin(r: *R, nodes: Nodes) ![]const u8 {
    const keys = try r.a.dupe([]const u8, nodes.keys());
    std.mem.sort([]const u8, keys, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.less);
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    for (keys) |key| {
        const n = nodes.get(key).?;
        hash.update(n.path);
        hash.update(&.{ 0, @intFromBool(n.directory), @intFromBool(n.executable) });
        hash.update(&@import("skills.zig").hash(n.data));
    }
    return std.fmt.allocPrint(r.a, "{x}", .{&hash.finalResult()});
}
fn remoteNodes(r: *R, repo: []const u8, sha: []const u8) !Nodes {
    if (!sources.validCommit(sha)) return error.InvalidGitCommit;
    return contents(r, try sources.api(r, repo, try std.mem.concat(r.a, u8, &.{ "tarball/", sha }), compressed), true);
}
pub fn catalog(s: store.Store, src: []const u8, tracking: ?[]const u8) !markets.Catalog {
    const r = s.r;
    const repo = sources.repository(src);
    var origin = repo orelse try r.realPath(src);
    var nodes: Nodes = .empty;
    var revision: []const u8 = undefined;
    const branch = if (repo) |name| tracking orelse try sources.defaultBranch(r, name) else null;
    if (repo) |name| {
        revision = try sources.commit(r, name, branch.?);
        nodes = try remoteNodes(r, name, revision);
    } else {
        if (std.mem.endsWith(u8, origin, "/.claude-plugin/marketplace.json")) origin = std.fs.path.dirname(std.fs.path.dirname(origin).?).?;
        if (store.within(s.root, origin) or store.within(origin, s.root)) return error.CatalogOverlapsRegistry;
        var dir = try Dir.cwd().openDir(r.io, origin, .{ .iterate = true, .follow_symlinks = false });
        defer dir.close(r.io);
        var total: usize = 0;
        try localNodes(r, dir, "", &nodes, &total);
        revision = try treePin(r, nodes);
    }
    var cat = try markets.parse(r, (nodes.get(".claude-plugin/marketplace.json") orelse return error.MissingMarketplaceManifest).data, origin, revision);
    cat.tracking_ref = branch;
    if (repo == null) {
        var cache = try store.sub(r, s.dir, ".catalog-trees", true);
        defer cache.close(r.io);
        var nonce: [16]u8 = undefined;
        try r.io.randomSecure(&nonce);
        const tmp = try std.fmt.allocPrint(r.a, ".stage-{x}", .{&nonce});
        var dir = try store.sub(r, cache, tmp, true);
        defer dir.close(r.io);
        defer cache.deleteTree(r.io, tmp) catch {};
        try writeTree(r, dir, nodes);
        cache.renamePreserve(tmp, cache, revision, r.io) catch |err| if (err != error.PathAlreadyExists) return err;
    }
    return cat;
}
fn subtree(r: *R, nodes: Nodes, dir: []const u8) !Nodes {
    if (dir.len == 0) return nodes;
    if (!m.path(dir)) return error.InvalidCatalogPath;
    const prefix = try std.mem.concat(r.a, u8, &.{ dir, "/" });
    var result: Nodes = .empty;
    for (nodes.values()) |item| if (std.mem.startsWith(u8, item.path, prefix)) {
        var n = item;
        n.path = item.path[prefix.len..];
        try result.put(r.a, try std.ascii.allocLowerString(r.a, n.path), n);
    };
    return result;
}
fn sameOrigin(old: store.Receipt, src: []const u8, selection: ?markets.Selection) bool {
    if (!eq(old.source, src)) return false;
    if (selection) |sel| return eq(old.marketplace orelse "", sel.catalog.name) and eq(old.catalog_origin orelse "", sel.catalog.origin) and eq(old.subdir, sel.entry.subdir);
    return old.marketplace == null;
}
pub fn register(r: *R, home: ?[]const u8, input: []const u8, expected: ?[]const u8, upgrade: ?[]const u8, scope: store.Scope, selection: ?markets.Selection, update: bool) !store.Receipt {
    if (expected) |pin| if (!store.digest(pin)) return r.usage("--sha256 requires 64 lowercase hexadecimal digits", .{});
    const source = if (selection) |sel| sel.entry.repo orelse sel.catalog.origin else releases.official(input) orelse input;
    const rel = if (selection == null) releases.parse(source) else null;
    const repo = if (rel == null) sources.repository(source) else null;
    const src = repo orelse if (rel != null or selection != null) source else try r.realPath(source);
    var s = try store.Store.open(r, home, true);
    defer s.close();
    try s.select(scope, true);
    const prior_ref = if (upgrade) |id| (try s.active(id)).tracking_ref else null;
    const relative = selection != null and selection.?.entry.repo == null;
    const branch = if (repo) |name| if (relative) selection.?.catalog.tracking_ref else prior_ref orelse try sources.defaultBranch(r, name) else null;
    const commit = if (repo) |name| if (relative) selection.?.catalog.revision else try sources.commit(r, name, branch.?) else null;
    if (upgrade) |id| if (commit) |sha| {
        const lock = try s.lock(id);
        defer lock.close(r.io);
        const old = try s.active(id);
        if (expected == null and old.commit != null and eq(old.commit.?, sha) and sameOrigin(old, src, selection)) return old;
    };
    var nodes: Nodes = .empty;
    var pin: []const u8 = undefined;
    if (selection != null and repo == null) {
        const rev = selection.?.catalog.revision;
        if (!store.digest(rev)) return error.InvalidCatalogRevision;
        var cache = try store.sub(r, s.dir, ".catalog-trees", false);
        defer cache.close(r.io);
        var tree = try store.sub(r, cache, rev, false);
        defer tree.close(r.io);
        var total: usize = 0;
        try localNodes(r, tree, "", &nodes, &total);
        if (!eq(try treePin(r, nodes), rev)) return error.CatalogCacheChanged;
        pin = rev;
    } else {
        if (commit) |sha| if (!sources.validCommit(sha)) return error.InvalidGitCommit;
        const bytes = if (commit) |sha| try sources.api(r, src, try std.mem.concat(r.a, u8, &.{ "tarball/", sha }), compressed) else if (rel) |v| try releases.download(r, v, compressed) else try Dir.cwd().readFileAlloc(r.io, src, r.a, .limited(compressed));
        pin = try r.a.dupe(u8, &@import("skills.zig").hash(bytes));
        nodes = try contents(r, bytes, repo != null);
    }
    if (expected) |wanted| if (!eq(wanted, pin)) return error.ArchivePinMismatch;
    if (selection) |sel| {
        nodes = try subtree(r, nodes, sel.entry.subdir);
        pin = try treePin(r, nodes);
    }
    if (!nodes.contains("plugin.json") and !nodes.contains(".claude-plugin/plugin.json") and !(selection != null and selection.?.entry.defaults.optional_manifest)) {
        if (nodes.get(".claude-plugin/marketplace.json")) |cat| {
            try markets.hint(r, cat.data, src);
        }
        return error.MissingManifest;
    }
    var random: [16]u8 = undefined;
    try r.io.randomSecure(&random);
    const stage = try std.fmt.allocPrint(r.a, ".stage-{x}", .{&random});
    try s.dir.createDir(r.io, stage, .fromMode(0o700));
    defer s.dir.deleteTree(r.io, stage) catch {};
    var d = try store.sub(r, s.dir, stage, false);
    defer d.close(r.io);
    try store.directoryFile(d).lock(r.io, .exclusive);
    try writeTree(r, d, nodes);
    const defaults = if (selection) |sel| sel.entry.defaults else null;
    const v = try m.loadWith(r, d, defaults);
    const id = m.str(v, "id");
    const version = m.str(v, "version");
    if (selection) |sel| if (!eq(id, sel.entry.name)) return error.CatalogIdentityMismatch;
    if (rel) |release_info| if (!eq(id, release_info.id) or !eq(version, release_info.version)) return error.ReleaseIdentityMismatch;
    const official = releases.official(id);
    if (official) |locator| if (!eq(src, locator)) return r.fail("plugin ID {s} is reserved for {s}", .{ id, locator });
    if (upgrade) |wanted| if (!eq(id, wanted)) return error.UpgradeIdentityMismatch;
    const lock = try s.lock(id);
    defer lock.close(r.io);
    const old = try s.get(id);
    var previous: ?[]const u8 = null;
    if (upgrade != null) {
        if (old == null or !old.?.active) return r.fail("no active installation to upgrade", .{});
        if (old.?.digest == null) return r.fail("cannot upgrade a development link", .{});
        if (rel == null and !sameOrigin(old.?, src, selection)) return r.fail("upgrade source differs from installed origin", .{});
        const prior = releases.parse(old.?.source);
        if (if (rel) |next| prior == null or !eq(prior.?.repo, next.repo) else !eq(src, old.?.source)) return r.fail("upgrade source differs from installed origin", .{});
        if (update and commit == null and eq(pin, old.?.digest.?) and eq(src, old.?.source)) return old.?;
        if (commit) |sha| {
            if (old.?.commit == null) return error.UpgradeIdentityMismatch;
            if (eq(sha, old.?.commit.?)) return old.?;
        } else if (selection != null) {
            if (eq(pin, old.?.digest.?)) return old.?;
        } else if (!m.newer(version, old.?.version)) return r.fail("version {s} must be higher than installed version {s}", .{ version, old.?.version });
        previous = old.?.digest;
    } else if (old != null and old.?.active) return error.PluginAlreadyActive;
    // Keep the switch only across a continuous series of upgrades with the same effects.
    var generation = try r.a.dupe(u8, &@import("skills.zig").hash(&random));
    if (previous != null) {
        var tree = try s.tree(old.?);
        defer tree.close(r.io);
        const prior = try m.loadWith(r, tree, old.?.catalog_defaults);
        const hooks = m.list(v, "hooks");
        const old_hooks = m.list(prior, "hooks");
        // API 1 permits only watch.tick and one optional worker.request effect.
        if (hooks.len == old_hooks.len and (hooks.len == 0 or m.list(hooks[0], "effects").len == m.list(old_hooks[0], "effects").len))
            generation = try r.a.dupe(u8, old.?.generation.?);
    }
    const rc = store.Receipt{
        .catalog_defaults = defaults,
        .marketplace = if (selection) |sel| sel.catalog.name else null,
        .catalog_origin = if (selection) |sel| sel.catalog.origin else null,
        .catalog_revision = if (selection) |sel| sel.catalog.revision else null,
        .subdir = if (selection) |sel| sel.entry.subdir else "",
        .scope = scope,
        .commit = commit,
        .tracking_ref = branch,
        .unsupported = try m.unsupportedNames(r, v),
        .generation = generation,
        .id = id,
        .operation = if (upgrade != null) .upgrade else .install,
        .version = version,
        .source = src,
        .root = try r.path(&.{ s.root, id, pin }),
        .digest = pin,
        .previous_digest = previous,
    };
    if (official == null) try @import("plugins.zig").confirmPackage(r, rc, v, nodes.count());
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
