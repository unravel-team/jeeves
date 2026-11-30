// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const Runtime = @import("runtime.zig").Runtime;
const tasks = @import("tasks.zig");
const state = @import("state.zig");

pub const Heartbeat = struct {
    terminal: @import("terminal_host.zig").Ownership = .{},
    tab_id: []const u8 = "",
    pid: i32 = 0,
    session_id: []const u8 = "",
    block_id: []const u8 = "",
    enabled: bool = false,
    checked_at: f64 = 0,
    ready: usize = 0,
    active: usize = 0,
    @"error": ?[]const u8 = null,
    ready_fingerprint: []const u8 = "",
    waiting_fingerprint: []const u8 = "",
    revisit_fingerprint: []const u8 = "",
    pub fn jsonStringify(h: Heartbeat, j: *std.json.Stringify) !void {
        try j.beginObject();
        inline for (@typeInfo(Heartbeat).@"struct".field_names) |field| {
            const value = @field(h, field);
            if (@TypeOf(value) == ?[]const u8) {
                if (value) |s| if (s.len != 0) {
                    try j.objectField(field);
                    try j.write(s);
                };
            } else if (comptime std.mem.eql(u8, field, "tab_id")) {
                if (value.len != 0) {
                    try j.objectField(field);
                    try j.write(value);
                }
            } else {
                try j.objectField(field);
                try j.write(value);
            }
        }
        try j.endObject();
    }
};
fn fingerprint(r: *Runtime, items: []const tasks.Issue, revisit: bool) ![]const u8 {
    const rows = try r.a.alloc([2][]const u8, items.len);
    for (items, rows) |item, *row| row.* = .{ item.id, (if (revisit) item.defer_until else item.updated_at) orelse "" };
    std.mem.sort([2][]const u8, rows, {}, struct {
        fn less(_: void, a: [2][]const u8, b: [2][]const u8) bool {
            return std.mem.lessThan(u8, a[0], b[0]);
        }
    }.less);
    var encoded = try std.json.Stringify.valueAlloc(r.a, rows, .{});
    // Fingerprints are persisted JSON *strings*. Match Go's HTML-safe escapes
    // inside that string, not merely structurally equivalent outer JSON.
    for ([_][]const u8{ "<", ">", "&", "\u{2028}", "\u{2029}" }, [_][]const u8{ "\\u003c", "\\u003e", "\\u0026", "\\u2028", "\\u2029" }) |from, to| encoded = try std.mem.replaceOwned(u8, r.a, encoded, from, to);
    return encoded;
}
const Row = struct { id: []const u8, title: []const u8 };
fn summary(r: *Runtime, items: []const tasks.Issue) ![]Row {
    const rows = try r.a.alloc(Row, items.len);
    for (items, rows) |item, *row| row.* = .{ .id = item.id, .title = item.title };
    return rows;
}
pub fn run(i: Instance, interval: f64, checks: usize, watchdog_every: f64) !usize {
    const r = i.r;
    const held = try state.lock(r, try i.state("watch.lock"), false);
    defer held.close(r.io);
    const heartbeat_path = try i.state("heartbeat.json");
    const events_path = try i.state("events.jsonl");
    var old: Heartbeat = if (try r.read(heartbeat_path)) |bytes| try r.json(Heartbeat, bytes) else .{};
    // Only fingerprints survive a poll. Everything decoded from tools has a poll lifetime.
    var old_arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer old_arena.deinit();
    var count: usize = 0;
    while (checks == 0 or count < checks) {
        if (count > 0) try std.Io.sleep(r.io, .fromNanoseconds(@intFromFloat(interval * 1e9)), .awake);
        count += 1;
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        var poll_runtime: Runtime = .{ .a = arena.allocator(), .io = r.io, .env = r.env };
        var current = i;
        current.r = &poll_runtime;
        const location = try (try @import("terminal_host.zig").read(current)).current();
        var h: Heartbeat = .{ .terminal = location.terminal, .tab_id = location.tab, .pid = std.c.getpid(), .session_id = location.group, .block_id = location.pane, .enabled = true, .checked_at = r.now(), .ready_fingerprint = old.ready_fingerprint, .waiting_fingerprint = old.waiting_fingerprint, .revisit_fingerprint = old.revisit_fingerprint };
        const result = tasks.query(current);
        if (result) |t| {
            var waiting: std.array_list.Managed(tasks.Issue) = .init(poll_runtime.a);
            var supervised: usize = 0;
            for (t.active) |item| {
                var parked = false;
                for (item.labels orelse &.{}) |label| if (std.mem.eql(u8, label, "jeeves:needs-you")) {
                    parked = true;
                };
                if (parked) try waiting.append(item) else supervised += 1;
            }
            h.ready = t.ready.len;
            h.active = t.active.len;
            h.ready_fingerprint = try fingerprint(&poll_runtime, t.ready, false);
            h.waiting_fingerprint = try fingerprint(&poll_runtime, waiting.items, false);
            h.revisit_fingerprint = try fingerprint(&poll_runtime, t.revisit, true);
            const changed = (t.ready.len > 0 and !std.mem.eql(u8, h.ready_fingerprint, old.ready_fingerprint)) or (waiting.items.len > 0 and !std.mem.eql(u8, h.waiting_fingerprint, old.waiting_fingerprint)) or (t.revisit.len > 0 and !std.mem.eql(u8, h.revisit_fingerprint, old.revisit_fingerprint));
            if (supervised > 0 or changed) try state.appendJSON(&poll_runtime, events_path, .{ .event = "tasks", .ready = try summary(&poll_runtime, t.ready), .active = try summary(&poll_runtime, t.active), .revisit = try summary(&poll_runtime, t.revisit) });
        } else |err| {
            h.@"error" = poll_runtime.diagnostic orelse @import("errors.zig").reason(err);
            try state.appendJSON(&poll_runtime, events_path, .{ .event = "task-check-error", .@"error" = h.@"error".? });
        }
        try state.atomicJSON(&poll_runtime, heartbeat_path, h);
        // Copy before releasing the old generation, since query failure retains it.
        const ready = try poll_runtime.a.dupe(u8, h.ready_fingerprint);
        const waiting = try poll_runtime.a.dupe(u8, h.waiting_fingerprint);
        const revisit = try poll_runtime.a.dupe(u8, h.revisit_fingerprint);
        _ = old_arena.reset(.retain_capacity);
        old.ready_fingerprint = try old_arena.allocator().dupe(u8, ready);
        old.waiting_fingerprint = try old_arena.allocator().dupe(u8, waiting);
        old.revisit_fingerprint = try old_arena.allocator().dupe(u8, revisit);
        @import("session_learning.zig").poll(current) catch |err| try state.appendJSON(&poll_runtime, events_path, .{ .event = "session-learning-check-error", .@"error" = poll_runtime.diagnostic orelse @import("errors.zig").reason(err) });
        if (result) |_| {
            maybeWatchdog(current, watchdog_every) catch |err| try state.appendJSON(&poll_runtime, events_path, .{ .event = "watchdog-error", .@"error" = poll_runtime.diagnostic orelse @import("errors.zig").reason(err) });
        } else |_| {}
    }
    return count;
}
fn maybeWatchdog(i: Instance, every: f64) !void {
    if (i.deputy.len != 0) return;
    const r = i.r;
    const path = try i.state("watchdog-clock.json");
    const Clock = struct { started_at: f64 = 0 };
    const prior: Clock = if (try r.read(path)) |bytes| try r.json(Clock, bytes) else .{};
    if (prior.started_at == 0 or r.now() - prior.started_at >= every) {
        try state.atomicJSON(r, path, Clock{ .started_at = r.now() });
        if (prior.started_at != 0) _ = try @import("watchdog.zig").dispatch(i);
    }
}
