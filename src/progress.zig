// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const vcs = @import("vcs.zig");
const workers = @import("workers.zig");
const state = @import("util").files;
const Str = []const u8;
const eq = std.mem.eql;
pub const Fact = struct {
    id: Str,
    worker: Str = "",
    revision: Str = "-",
    last_change: f64,
    last_message: f64 = 0,
    live: Str = "unknown",
    attached: bool = false,
    resumable: bool = false,
    baseline_revision: Str = "",
    reviewed_revision: Str = "",
    suspect: Str = "",
    pub fn age(f: Fact, now: f64) f64 {
        return @max(0, now - @max(f.last_change, f.last_message));
    }
    pub fn classify(f: Fact, now: f64) Str {
        if (eq(u8, f.live, "owner-gone") or (eq(u8, f.live, "pane-gone") and !f.resumable)) return "gone";
        if (f.age(now) >= 3600) return "stalled";
        const baseline = if (f.reviewed_revision.len > 0) f.reviewed_revision else f.baseline_revision;
        if (baseline.len > 0 and !eq(u8, f.revision, "-") and !eq(u8, baseline, f.revision)) return "grown";
        return "";
    }
};
pub fn load(i: Instance) ![]Fact {
    const bytes = (try i.r.read(try i.r.path(&.{ i.base_state, "progress.json" }))) orelse return &.{};
    return i.r.json([]Fact, bytes);
}
pub fn save(i: Instance, facts: []Fact) !void {
    try state.atomicJSON(i.r, try i.state("progress.json"), facts);
}
pub fn lookup(facts: []Fact, id: Str) ?*Fact {
    for (facts) |*f| if (eq(u8, f.id, id)) return f;
    return null;
}
fn revision(i: Instance, path: Str) !Str {
    if (try vcs.useJJ(i, path)) return std.mem.trim(u8, try vcs.jjRead(i, path, &.{ "--at-op=@", "log", "--no-graph", "-r", "@", "-T", "commit_id" }), " \t\r\n");
    if (!vcs.exists(i, try i.r.path(&.{ path, ".git" }))) return "-";
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    hash.update(try vcs.gitRead(i, path, &.{ "rev-parse", "HEAD" }));
    hash.update(try vcs.gitRead(i, path, &.{ "diff", "--no-color", "--no-ext-diff", "--no-textconv", "--binary", "HEAD" }));
    return std.fmt.allocPrint(i.r.a, "{x}", .{&hash.finalResult()});
}
fn latest(i: Instance, path: Str, name: Str) !f64 {
    const file = std.Io.Dir.cwd().openFile(i.r.io, path, .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => return 0,
        else => return err,
    };
    defer file.close(i.r.io);
    var buf: [65536]u8 = undefined;
    const offset = (try file.length(i.r.io)) -| buf.len;
    const n = try file.readPositionalAll(i.r.io, &buf, offset);
    var lines = std.mem.splitBackwardsScalar(u8, buf[0..n], '\n');
    while (lines.next()) |line| {
        if (offset != 0 and line.ptr == buf[0..].ptr) break;
        const msg = std.json.parseFromSlice(struct { from: Str, at: Str, event: Str }, i.r.a, line, .{ .ignore_unknown_fields = true }) catch continue;
        defer msg.deinit();
        if (eq(u8, msg.value.event, "message") and eq(u8, msg.value.from, name)) return @as(f64, @floatFromInt(@import("util").rfc3339.timestamp(msg.value.at) catch continue)) / 1e9;
    }
    return 0;
}
pub fn sample(i: Instance, prior: []Fact, listed: []workers.Listed, id: Str, coordinator: Str, inbox: Str) !Fact {
    const now = i.r.now();
    var newest: ?workers.Listed = null;
    for (listed) |w| {
        if (w.role == .worker and eq(u8, w.task_id, id) and eq(u8, w.coordinator, coordinator) and (newest == null or w.started_at > newest.?.started_at)) newest = w;
    }
    var f = if (lookup(prior, id)) |old| old.* else Fact{ .id = id, .last_change = now };
    if (newest) |w| {
        const guard = i.r.guardDiagnostic();
        defer guard.deinit();
        f.worker = w.name;
        f.live = w.live;
        f.attached = w.attached;
        f.resumable = w.resumable;
        const rev = revision(i, w.cwd) catch f.revision;
        if (!eq(u8, f.revision, rev)) {
            f.revision = rev;
            f.last_change = now;
        }
        if (f.baseline_revision.len == 0 and !eq(u8, rev, "-")) f.baseline_revision = rev;
        f.last_message = @max(f.last_message, try latest(i, inbox, w.name));
    } else {
        f.live = "unknown";
        f.attached = false;
    }
    f.suspect = f.classify(now);
    return f;
}
