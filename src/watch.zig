// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const Runtime = @import("runtime.zig").Runtime;
const tasks = @import("tasks.zig");
const state = @import("util").files;

const Fingerprint = [64]u8;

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
    tasks_fingerprint: ?Fingerprint = null,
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
const Row = struct {
    id: []const u8,
    title: []const u8,

    fn less(_: void, a: Row, b: Row) bool {
        return switch (std.mem.order(u8, a.id, b.id)) {
            .lt => true,
            .gt => false,
            .eq => std.mem.lessThan(u8, a.title, b.title),
        };
    }
};
fn summary(r: *Runtime, items: []const tasks.Issue) ![]Row {
    const rows = try r.a.alloc(Row, items.len);
    for (items, rows) |item, *row| row.* = .{ .id = item.id, .title = item.title };
    std.mem.sortUnstable(Row, rows, {}, Row.less);
    return rows;
}
const TaskEvent = struct {
    event: []const u8 = "tasks",
    ready: []const Row,
    active: []const Row,
    inbox: []const Row,

    fn fingerprint(e: TaskEvent, r: *Runtime) !Fingerprint {
        const encoded = try std.json.Stringify.valueAlloc(r.a, e, .{});
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(encoded, &digest, .{});
        return std.fmt.bytesToHex(digest, .lower);
    }
};
pub fn readHeartbeat(i: Instance) !?Heartbeat {
    const heartbeat = try i.r.json(?Heartbeat, (try i.r.read(try i.state("heartbeat.json"))) orelse return null);
    if (heartbeat) |h| try @import("terminal_host.zig").validateReceipt(i, h.terminal, "heartbeat.json");
    return heartbeat;
}
pub fn run(i: Instance, interval: f64, checks: usize, watchdog_every: f64) !usize {
    const r = i.r;
    const held = try state.lock(r, try i.state("watch.lock"), false);
    defer held.close(r.io);
    const heartbeat_path = try i.state("heartbeat.json");
    const events_path = try i.state("events.jsonl");
    var previous = if (try readHeartbeat(i)) |h| h.tasks_fingerprint else null;
    var previous_replies: ?[64]u8 = null;
    var ticks: std.Io.Group = .init;
    defer ticks.cancel(r.io);
    var count: usize = 0;
    while (checks == 0 or count < checks) {
        if (count > 0) try std.Io.sleep(r.io, .fromNanoseconds(@intFromFloat(interval * 1e9)), .awake);
        count += 1;
        var arena = std.heap.ArenaAllocator.init(std.heap.smp_allocator);
        defer arena.deinit();
        var poll_runtime: Runtime = .{ .a = arena.allocator(), .io = r.io, .env = r.env };
        var current = i;
        current.r = &poll_runtime;
        const location = try @import("terminal_host.zig").caller(current);
        var h: Heartbeat = .{ .terminal = location.terminal, .tab_id = location.tab, .pid = std.c.getpid(), .session_id = location.group, .block_id = location.pane, .enabled = true, .checked_at = r.now(), .tasks_fingerprint = previous };
        if (current.deputy.len == 0) @import("operator_replies.zig").hint(current, events_path, &previous_replies) catch |err| try state.appendJSON(&poll_runtime, events_path, .{ .event = "operator-replies-error", .@"error" = poll_runtime.takeDiagnostic(err), .enqueued_at = r.now() });
        if (current.deputy.len == 0) @import("deputies.zig").checkHeartbeats(current, events_path) catch |err| try state.appendJSON(&poll_runtime, events_path, .{ .enqueued_at = r.now(), .event = "deputy-check-error", .@"error" = poll_runtime.takeDiagnostic(err) });
        const result = tasks.query(current);
        if (result) |t| {
            h.ready = t.ready.len;
            h.active = t.active.len;
            const event: TaskEvent = .{
                .ready = try summary(&poll_runtime, t.ready),
                .active = try summary(&poll_runtime, t.active),
                .inbox = try summary(&poll_runtime, t.inbox),
            };
            h.tasks_fingerprint = try event.fingerprint(&poll_runtime);
            const has_work = t.ready.len > 0 or t.active.len > 0 or t.inbox.len > 0;
            if (has_work and !std.meta.eql(previous, h.tasks_fingerprint)) try state.appendJSON(&poll_runtime, events_path, .{ .enqueued_at = r.now(), .event = event.event, .ready = event.ready, .active = event.active, .inbox = event.inbox });
        } else |err| {
            h.@"error" = poll_runtime.takeDiagnostic(err);
            try state.appendJSON(&poll_runtime, events_path, .{ .enqueued_at = r.now(), .event = "task-check-error", .@"error" = h.@"error".? });
        }
        try state.atomicJSON(&poll_runtime, heartbeat_path, h);
        previous = h.tasks_fingerprint;
        @import("plugin_schedule.zig").poll(i, &poll_runtime, &ticks) catch {};
        if (result) |_| {
            maybeWatchdog(current, watchdog_every) catch |err| {
                if (err == error.Canceled) return err;
                try state.appendJSON(&poll_runtime, events_path, .{ .enqueued_at = r.now(), .event = "watchdog-error", .@"error" = poll_runtime.takeDiagnostic(err) });
            };
        } else |_| {}
    }
    try ticks.await(r.io);
    return count;
}
fn maybeWatchdog(i: Instance, every: f64) !void {
    if (i.deputy.len != 0) return;
    const r = i.r;
    const path = try i.state("watchdog-clock.json");
    const Clock = struct { started_at: f64 = 0 };
    const prior: Clock = if (try r.read(path)) |bytes| try r.json(Clock, bytes) else .{};
    const due = prior.started_at == 0 or r.now() - prior.started_at >= every;
    if (due) {
        try state.atomicJSON(r, path, Clock{ .started_at = r.now() });
    }
    _ = try @import("watchdog.zig").tick(i, due and prior.started_at != 0);
}
