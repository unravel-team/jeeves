// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Str = []const u8;
const Instance = @import("instance.zig").Instance;
const eql = std.mem.eql;
const store = @import("report_store.zig");
const safe = @import("confined.zig");
const Runtime = @import("runtime.zig").Runtime;
const trim = @import("text.zig").trim;
pub const Receipt = struct { id: Str, path: Str, entry_id: Str, revision: Str, at: Str, text: Str, old_entry_id: Str, old_revision: Str };
pub const Reply = struct { id: Str, path: Str, entry_id: Str, revision: Str, at: Str, text: Str };
fn valid(bytes: Str, multiline: bool) bool {
    const view = std.unicode.Utf8View.init(bytes) catch return false;
    var it = view.iterator();
    while (it.nextCodepoint()) |c| {
        if (multiline and (c == '\n' or c == '\t')) continue;
        if (c < 32 or (c >= 127 and c <= 159) or c == 0x2028 or c == 0x2029) return false;
    }
    return trim(bytes).len != 0;
}
pub fn input(r: *Runtime) !Str {
    var buf: [4096]u8 = undefined;
    var reader = std.Io.File.Reader.init(.stdin(), r.io, &buf);
    const raw = reader.interface.allocRemaining(r.a, .limited(8192)) catch return r.fail("invalid: reply must be 1–8192 bytes", .{});
    const body = try std.mem.replaceOwned(u8, r.a, raw, "\r\n", "\n");
    if (!valid(body, true)) return r.fail("invalid: reply must be nonblank UTF-8 without control characters", .{});
    return body;
}
pub fn quote(i: Instance, body: Str) !Str {
    const name = i.config.operator.name;
    if (!valid(name, false)) return i.r.fail("invalid: operator.name must be one nonblank line", .{});
    const lines = try std.mem.replaceOwned(u8, i.r.a, body, "\n", "\n> ");
    return std.fmt.allocPrint(i.r.a, "> {s} (via another agent): {s}", .{ name, lines });
}
fn before(_: void, a: Reply, b: Reply) bool {
    return if (eql(u8, a.at, b.at)) std.mem.lessThan(u8, a.id, b.id) else std.mem.lessThan(u8, a.at, b.at);
}
fn manager(i: Instance) !void {
    try @import("deputies.zig").mainOnly(i);
    for (@import("worker_intercom.zig").keys) |key| if (i.r.env.get(key)) |value| if (value.len != 0) return i.r.fail("Only the main manager may review replies", .{});
}
fn receipt(i: Instance, d: std.Io.Dir, file: Str) !Receipt {
    const data = try safe.readAt(i.r, d, file);
    const rec = try std.json.parseFromSliceLeaky(Receipt, i.r.a, data, .{});
    if (!store.hex(rec.id) or !eql(u8, rec.id, file[0 .. file.len - 5])) return error.InvalidReceipt;
    return rec;
}
pub fn pendingEntryIds(i: Instance) !std.StringHashMap(void) {
    var ids = std.StringHashMap(void).init(i.r.a);
    var d = safe.directory(i.r, i.base_state, store.mailbox) catch |err| if (err == error.FileNotFound) return ids else return err;
    defer d.close(i.r.io);
    var it = d.iterate();
    while (try it.next(i.r.io)) |entry| {
        if (!std.mem.endsWith(u8, entry.name, ".json")) continue;
        const rec = try receipt(i, d, entry.name);
        try ids.put(rec.entry_id, {});
    }
    return ids;
}
pub fn pending(i: Instance) ![]const Reply {
    const r = i.r;
    try manager(i);
    const held = try store.lock(i);
    defer held.close(r.io);
    var d = safe.directory(r, i.base_state, store.mailbox) catch |err| if (err == error.FileNotFound) return &.{} else return err;
    defer d.close(r.io);
    var rows: std.array_list.Managed(Reply) = .init(r.a);
    var it = d.iterate();
    while (try it.next(r.io)) |entry| {
        if (!std.mem.endsWith(u8, entry.name, ".json")) continue;
        const rec = try receipt(i, d, entry.name);
        try rows.append(.{ .id = rec.id, .path = rec.path, .entry_id = rec.entry_id, .revision = rec.revision, .at = rec.at, .text = rec.text });
    }
    std.mem.sort(Reply, rows.items, {}, before);
    return rows.items;
}
pub fn ack(i: Instance, id: Str) !void {
    const r = i.r;
    try manager(i);
    if (!store.hex(id)) return r.usage("invalid: expected receipt ID", .{});
    const held = try store.lock(i);
    defer held.close(r.io);
    const file = try std.mem.concat(r.a, u8, &.{ id, ".json" });
    var d = try safe.directory(r, i.base_state, store.mailbox);
    defer d.close(r.io);
    try store.create(i, i.base_state, store.mailbox, "acknowledged");
    var done = try d.openDir(r.io, "acknowledged", .{ .follow_symlinks = false });
    defer done.close(r.io);
    _ = receipt(i, d, file) catch |err| {
        if (err != error.FileNotFound) return err;
        _ = receipt(i, done, file) catch return r.fail("unavailable: no such reply", .{});
        return;
    };
    try d.renamePreserve(file, done, file, r.io);
    try store.sync(i, done);
    try store.sync(i, d);
}
pub fn hint(i: Instance, path: Str, previous: *?[64]u8) !void {
    const rows = try pending(i);
    const ids = try i.r.a.alloc(Str, rows.len);
    for (rows, ids) |row, *id| id.* = row.id;
    const digest = @import("skills.zig").hash(try std.mem.join(i.r.a, "", ids));
    if (previous.*) |last| {
        if (std.meta.eql(last, digest)) return;
    }
    if (ids.len != 0 or previous.* != null) try @import("util").files.appendJSON(i.r, path, .{ .event = "operator-replies", .ids = ids, .enqueued_at = i.r.now() });
    previous.* = digest;
}
