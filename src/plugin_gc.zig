// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const store = @import("plugin_store.zig");
const auth = @import("plugin_runtime.zig");
const m = @import("plugin_manifest.zig");
const inst = @import("instance.zig");
const S = store.Store;
const Dir = std.Io.Dir;
const day = 86400;
const Counts = struct { trees: usize = 0, stages: usize = 0, snapshots: usize = 0, receipts: usize = 0 };
const Digests = std.StringHashMap(void);

fn aged(s: S, stat: std.Io.File.Stat, days: i64) bool {
    return std.Io.Clock.real.now(s.r.io).toSeconds() - stat.mtime.toSeconds() >= days * day;
}
fn nonce(name: []const u8) bool {
    if (name.len != 32) return false;
    for (name) |c| if (!std.ascii.isDigit(c) and !(c >= 'a' and c <= 'f')) return false;
    return true;
}

// Only remove the receipts snapshot, never arbitrary plugin state. Leave
// unfamiliar files and layouts alone, even if their names look like nonces.
fn snapshots(s: S, id: []const u8, counts: *Counts) !void {
    const io = s.r.io;
    const i = try inst.resolve(s.r, s.home.?);
    const base = try inst.canonicalFuture(s.r, i.config.state_dir);
    const path = try s.r.path(&.{ base, "plugins", id });
    if (auth.overlaps(path, s.root) or auth.overlaps(path, try auth.path(s))) return error.UnsafeSnapshotDirectory;
    var d = Dir.cwd().openDir(io, base, .{ .follow_symlinks = false }) catch |e| if (e == error.FileNotFound) return else return e;
    defer d.close(io);
    var plugins = store.sub(s.r, d, "plugins", false) catch |e| if (e == error.FileNotFound) return else return e;
    defer plugins.close(io);
    var state = auth.private(s, plugins, id, false) catch |e| if (e == error.FileNotFound) return else return e;
    defer state.close(io);
    var it = state.iterate();
    while (try it.next(io)) |entry| {
        if (entry.kind != .directory or !std.mem.startsWith(u8, entry.name, ".jeeves-tick-") or !nonce(entry.name[13..])) continue;
        var temp = try auth.private(s, state, entry.name, false);
        defer temp.close(io);
        if (!aged(s, try temp.stat(io), 1) or !try store.directoryFile(temp).tryLock(io, .exclusive)) continue;
        var contents = temp.iterate();
        const only = (try contents.next(io)) orelse continue;
        if (only.kind != .directory or !m.eq(only.name, "receipts") or try contents.next(io) != null) continue;
        var receipts = try store.sub(s.r, temp, "receipts", false);
        defer receipts.close(io);
        var files = receipts.iterate();
        while (try files.next(io)) |file| {
            if (file.kind != .file or !receiptName(file.name)) break;
        } else {
            try receipts.setPermissions(io, .fromMode(0o700));
            try temp.deleteTree(io, "receipts");
            try state.deleteDir(io, entry.name);
            counts.snapshots += 1;
        }
    }
}
fn receiptName(name: []const u8) bool {
    return name.len == 69 and m.eq(name[64..], ".json") and store.digest(name[0..64]);
}

fn scan(s: S, id: []const u8, kept: *Digests, counts: *Counts) !bool {
    const io = s.r.io;
    var base = auth.root(s, false) catch |e| if (e == error.FileNotFound) return true else return e;
    defer base.close(io);
    var it = base.iterate();
    while (try it.next(io)) |entry| {
        if (entry.kind != .directory or !store.digest(entry.name)) return error.InvalidInstanceDirectory;
        const selected = s.explicit and m.eq(entry.name, &@import("skills.zig").hash(s.home.?));
        var instance = try auth.private(s, base, entry.name, false);
        defer instance.close(io);
        var ns = auth.private(s, instance, "plugin-jobs", false) catch |e| if (e == error.FileNotFound) continue else return e;
        defer ns.close(io);
        var ad = auth.private(s, ns, id, false) catch |e| if (e == error.FileNotFound) continue else return e;
        defer ad.close(io);
        // Never wait here: the tick can hold this lock while it waits for the registry lock.
        if (!try store.directoryFile(ad).tryLock(io, .exclusive)) return false;
        if (selected) try snapshots(s, id, counts);
        var runs = auth.private(s, ad, "runs", false) catch |e| if (e == error.FileNotFound) continue else return e;
        defer runs.close(io);
        var jobs = try auth.private(s, ad, "jobs", false);
        defer jobs.close(io);
        var records = runs.iterate();
        while (try records.next(io)) |file| {
            if (file.kind != .file or !receiptName(file.name)) return error.InvalidRunReceipt;
            const rec = (try @import("plugin_worker_job.zig").load(s, runs, id, file.name[0..64])) orelse return error.InvalidRunReceipt;
            if (rec.phase != .closed) {
                try kept.put(rec.digest, {});
            } else if (selected and aged(s, try runs.statFile(io, file.name, .{ .follow_symlinks = false }), 30)) {
                jobs.deleteFile(io, file.name) catch |e| if (e != error.FileNotFound) return e;
                try runs.deleteFile(io, file.name);
                counts.receipts += 1;
            }
        }
    }
    return true;
}

fn packages(s: S, id: []const u8, counts: *Counts) !void {
    const io = s.r.io;
    const lock = try s.lock(id);
    defer lock.close(io);
    var kept = Digests.init(s.r.a);
    var history = false;
    if (try s.get(id)) |rc| {
        history = true;
        if (rc.active) if (rc.digest) |dig| try kept.put(dig, {});
    }
    var dirs = s.global.iterate();
    while (try dirs.next(io)) |item| {
        if (!std.mem.startsWith(u8, item.name, ".project-") and !std.mem.startsWith(u8, item.name, ".local-")) continue;
        var scoped = s;
        scoped.receipts = try store.sub(s.r, s.global, item.name, false);
        defer scoped.receipts.close(io);
        if (try scoped.get(id)) |rc| {
            history = true;
            if (rc.active) if (rc.digest) |dig| try kept.put(dig, {});
        }
    }
    if (!history) return;
    if (!try scan(s, id, &kept, counts)) return;
    var parent = try store.sub(s.r, s.dir, id, false);
    defer parent.close(io);
    var it = parent.iterate();
    while (try it.next(io)) |entry| {
        if (entry.kind != .directory or !store.digest(entry.name) or kept.contains(entry.name)) continue;
        var tree = try store.sub(s.r, parent, entry.name, false);
        defer tree.close(io);
        if (!aged(s, try tree.stat(io), 1) or !try store.directoryFile(tree).tryLock(io, .exclusive)) continue;
        try parent.deleteTree(io, entry.name);
        counts.trees += 1;
    }
}
pub fn run(r: *@import("runtime.zig").Runtime, home: ?[]const u8) !Counts {
    var counts: Counts = .{};
    var s = S.open(r, home, false) catch |e| if (e == error.FileNotFound) return counts else return e;
    defer s.close();
    var it = s.dir.iterate();
    while (try it.next(r.io)) |entry| {
        if (entry.kind != .directory) continue;
        if (m.name(entry.name, true)) {
            try packages(s, entry.name, &counts);
        } else if (std.mem.startsWith(u8, entry.name, ".stage-") and nonce(entry.name[7..])) {
            var d = try store.sub(r, s.dir, entry.name, false);
            defer d.close(r.io);
            if (!aged(s, try d.stat(r.io), 1) or !try store.directoryFile(d).tryLock(r.io, .exclusive)) continue;
            try s.dir.deleteTree(r.io, entry.name);
            counts.stages += 1;
        }
    }
    return counts;
}
