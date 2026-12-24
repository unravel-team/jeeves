// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const Runtime = @import("runtime.zig").Runtime;
const state = @import("util").files;
const projects_watch = @import("projects_watch.zig");

const CursorEntry = struct {
    inode: ?u64 = null,
    offset: u64 = 0,
};

pub const Mode = enum { once, follow, wait };

pub fn run(original: Instance, out: *std.Io.Writer, mode: Mode, poll: f64, include_projects: bool) !void {
    const scope = try @import("worker_intercom.zig").resolve(original);
    try drain(scope.instance, out, mode, poll, scope.owner, include_projects);
}

fn loadCursors(r: *Runtime, checkpoint: []const u8) !std.StringHashMap(CursorEntry) {
    var map: std.StringHashMap(CursorEntry) = .init(r.a);
    const bytes = (try r.read(checkpoint)) orelse return map;
    const saved = try r.json(std.json.Value, bytes);
    if (saved != .object) return r.fail("invalid event cursor", .{});
    for (saved.object.keys(), saved.object.values()) |key, value| {
        switch (value) {
            .null => try map.put(key, .{ .inode = null, .offset = 0 }),
            .integer => |n| {
                if (n < 0) return r.fail("invalid negative cursor", .{});
                try map.put(key, .{ .inode = null, .offset = @intCast(n) });
            },
            .object => |obj| {
                const off = obj.get("offset") orelse return r.fail("invalid event cursor", .{});
                if (off != .integer or off.integer < 0) return r.fail("invalid event cursor", .{});
                var inode: ?u64 = null;
                if (obj.get("inode")) |ino| switch (ino) {
                    .null => {},
                    .integer => |v| {
                        if (v < 0) return r.fail("invalid event cursor", .{});
                        inode = @intCast(v);
                    },
                    else => return r.fail("invalid event cursor", .{}),
                };
                try map.put(key, .{ .inode = inode, .offset = @intCast(off.integer) });
            },
            else => return r.fail("invalid event cursor", .{}),
        }
    }
    return map;
}

fn saveCursors(r: *Runtime, checkpoint: []const u8, cursors: std.StringHashMap(CursorEntry)) !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.smp_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var root: std.json.ObjectMap = .{};
    var it = cursors.iterator();
    while (it.next()) |entry| {
        var obj: std.json.ObjectMap = .{};
        if (entry.value_ptr.inode) |ino| try obj.put(a, "inode", .{ .integer = @intCast(ino) });
        try obj.put(a, "offset", .{ .integer = @intCast(entry.value_ptr.offset) });
        try root.put(a, entry.key_ptr.*, .{ .object = obj });
    }
    try state.atomicJSON(r, checkpoint, std.json.Value{ .object = root });
}

const Source = struct { inbox: []const u8, offset: u64 };

// An intercom writer that died during its append leaves a line that is not a
// record. The next writer ends that line. Report where it is, leave it in the
// mailbox, and keep reading: a consumer parses every line that it receives.
fn corrupt(r: *Runtime, out: *std.Io.Writer, source: Source, len: usize) !void {
    try std.json.Stringify.value(.{
        .v = 1,
        .event = "intercom-corrupt-record",
        .enqueued_at = r.now(),
        .age_ms = 0,
        .inbox = source.inbox,
        .offset = source.offset,
        .bytes = len,
        .text = "Skipped an intercom line that is not a JSON record. A writer probably stopped during its append. The bytes remain in the inbox at this offset.",
    }, .{}, out);
    try out.writeByte('\n');
}

fn deliver(r: *Runtime, out: *std.Io.Writer, mode: Mode, bytes: []const u8, mailbox: ?Source) !void {
    const stamped = mode != .once and std.mem.indexOf(u8, bytes, "\"enqueued_at\"") != null;
    if (!stamped and mailbox == null) return out.writeAll(bytes);
    const parsed = std.json.parseFromSlice(std.json.Value, std.heap.smp_allocator, bytes, .{}) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return if (mailbox) |source| corrupt(r, out, source, bytes.len) else out.writeAll(bytes),
    };
    defer parsed.deinit();
    var event = parsed.value;
    if (event != .object) return if (mailbox) |source| corrupt(r, out, source, bytes.len) else out.writeAll(bytes);
    if (!stamped) return out.writeAll(bytes);
    const stamp = event.object.get("enqueued_at") orelse return out.writeAll(bytes);
    const at: f64 = switch (stamp) {
        .float => stamp.float,
        .integer => @floatFromInt(stamp.integer),
        else => return out.writeAll(bytes),
    };
    const age = @max(0, (r.now() - at) * 1000);
    if (!std.math.isFinite(age)) return out.writeAll(bytes);
    try event.object.put(parsed.arena.allocator(), "age_ms", .{ .float = @floor(age) });
    try std.json.Stringify.value(event, .{}, out);
    try out.writeByte('\n');
}

fn drain(i: Instance, out: *std.Io.Writer, mode: Mode, poll: f64, owner: ?@import("worker_intercom.zig").Owner, include_projects: bool) !void {
    const worker = owner != null;
    const r = i.r;
    const held = try state.lock(r, try i.state("events.lock"), false);
    defer held.close(r.io);
    const checkpoint = try i.state("events-cursor.json");
    var cursors = try loadCursors(r, checkpoint);
    const paths = [_][]const u8{ try i.state("events.jsonl"), try i.state("intercom/inbox.jsonl") };
    const watch_projects = mode != .once and !worker and include_projects;
    var proj_watcher = projects_watch.Watcher.init(std.heap.smp_allocator, 3);
    defer proj_watcher.deinit();
    var line: std.array_list.Managed(u8) = .init(std.heap.smp_allocator);
    defer line.deinit();
    var next_deadline_check: f64 = 0;
    while (true) {
        if (owner) |w| if (!try w.current(i)) return;
        if (!worker and r.now() >= next_deadline_check) {
            next_deadline_check = r.now() + 2;
            var arena = std.heap.ArenaAllocator.init(std.heap.smp_allocator);
            defer arena.deinit();
            var scoped: Runtime = .{ .a = arena.allocator(), .io = r.io, .env = r.env };
            var current = i;
            current.r = &scoped;
            const workers = @import("workers.zig");
            // An unreadable worker receipt must not interrupt intercom delivery.
            if (workers.loadAll(current)) |records| workers.checkDeadlines(current, records) catch {} else |_| {}
        }
        var cursor_dirty = false;
        var emitted = false;
        for (if (worker) paths[1..] else paths[0..]) |path| {
            const f = std.Io.Dir.cwd().openFile(r.io, path, .{}) catch |err| switch (err) {
                error.FileNotFound => continue,
                else => return err,
            };
            defer f.close(r.io);
            const st = try f.stat(r.io);
            const current_inode: u64 = @intCast(st.inode);
            const prev = cursors.get(path) orelse CursorEntry{};
            var offset = prev.offset;
            // Reset to 0 if the file was replaced (different inode) or truncated.
            if ((prev.inode != null and prev.inode.? != current_inode) or offset > st.size) offset = 0;
            var buffer: [16384]u8 = undefined;
            line.clearRetainingCapacity();
            var read_at = offset;
            var advanced = false;
            // Drain only this snapshot. A steady stream of appends must not
            // postpone the next generation check or checkpoint indefinitely.
            while (read_at < st.size) {
                const count = @min(buffer.len, st.size - read_at);
                const n = try f.readPositional(r.io, &.{buffer[0..count]}, read_at);
                if (n == 0) break;
                read_at += n;
                var begin: usize = 0;
                for (buffer[0..n], 0..) |c, at| if (c == '\n') {
                    try line.appendSlice(buffer[begin .. at + 1]);
                    try deliver(r, out, mode, line.items, if (path.ptr == paths[1].ptr) .{ .inbox = path, .offset = offset } else null);
                    offset += line.items.len;
                    advanced = true;
                    emitted = true;
                    line.clearRetainingCapacity();
                    begin = at + 1;
                };
                try line.appendSlice(buffer[begin..n]);
            }
            if (advanced) {
                // Flush output before checkpointing the durable cursor (at-least-once delivery),
                // batching fsyncs per drained burst instead of per single line.
                if (owner) |w| if (!try w.current(i)) return;
                try out.flush();
                if (owner) |w| if (!try w.current(i)) return;
                try cursors.put(path, .{ .inode = current_inode, .offset = offset });
                cursor_dirty = true;
            }
        }
        if (cursor_dirty) try saveCursors(r, checkpoint, cursors);
        if (watch_projects) {
            var arena = std.heap.ArenaAllocator.init(std.heap.smp_allocator);
            defer arena.deinit();
            var scoped: Runtime = .{ .a = arena.allocator(), .io = r.io, .env = r.env };
            var current = i;
            current.r = &scoped;
            const proj_emitted = proj_watcher.pollStep(current, out) catch |err| blk: {
                if (err == error.Canceled or err == error.WriteFailed) return err;
                try std.json.Stringify.value(.{ .enqueued_at = r.now(), .age_ms = 0, .@"error" = scoped.takeDiagnostic(err), .event = "projects-watch-error" }, .{}, out);
                try out.writeByte('\n');
                try out.flush();
                break :blk true;
            };
            if (proj_emitted) emitted = true;
        }
        if (mode == .once) return;
        if (mode == .wait and emitted) return;
        // Fence long polls promptly even when no mail arrives.
        var remaining = poll;
        if (owner) |w| while (remaining > 1) {
            try std.Io.sleep(r.io, .fromSeconds(1), .awake);
            if (!try w.current(i)) return;
            remaining -= 1;
        };
        try std.Io.sleep(r.io, .fromNanoseconds(@intFromFloat(remaining * 1e9)), .awake);
    }
}
