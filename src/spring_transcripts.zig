// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const spring = @import("spring_clean.zig");
const credentials = @import("spring_credentials.zig");
const V = spring.V;
fn isOpaque(key: []const u8, kind: []const u8) bool {
    for ([_][]const u8{ "encrypted_content", "encryptedContent", "thinking_signature", "reasoning_signature", "thought_signature", "thinkingSignature", "reasoningSignature", "thoughtSignature", "image_url", "image_data", "imageData", "image_base64", "base64", "b64_json", "hash", "sha256", "sha1", "md5", "checksum" }) |n| if (std.mem.eql(u8, key, n)) {
        return true;
    };
    if (std.mem.endsWith(u8, key, "_hash")) return true;
    if (std.mem.eql(u8, key, "signature")) return std.mem.eql(u8, kind, "thinking") or std.mem.eql(u8, kind, "reasoning") or std.mem.eql(u8, kind, "redacted_thinking");
    return std.mem.eql(u8, key, "data") and (std.mem.eql(u8, kind, "base64") or std.mem.eql(u8, kind, "image") or std.mem.eql(u8, kind, "input_image"));
}
fn prepare(r: *@import("runtime.zig").Runtime, v: *V, parent: []const u8) anyerror!void {
    switch (v.*) {
        .array => |*items| for (items.items) |*child| {
            try prepare(r, child, parent);
        },
        .object => |*obj| {
            const t = spring.string(obj.get("type") orelse .null);
            const kind = if (t.len > 0) t else parent;
            var n: usize = 0;
            while (n < obj.count()) {
                const key = obj.keys()[n];
                if (isOpaque(key, kind)) {
                    obj.orderedRemoveAt(n);
                    continue;
                }
                const child = &obj.values()[n];
                if (child.* == .string and (std.mem.eql(u8, key, "arguments") or std.mem.eql(u8, key, "input") or std.mem.eql(u8, key, "args"))) {
                    const text = std.mem.trim(u8, child.string, " \t\r\n");
                    if (text.len > 0 and (text[0] == '{' or text[0] == '[')) child.* = r.json(V, text) catch child.*;
                }
                try prepare(r, child, key);
                n += 1;
            }
        },
        else => {},
    }
}
fn keyName(key: []const u8) []const u8 {
    if (key.len == 0 or key.len > 64) return "[key]";
    for (key) |c| if (!(std.ascii.isAlphanumeric(c) or c == '_' or c == '-')) return "[key]";
    return key;
}
fn scanJSON(s: *spring.Scan, v: V, loc: credentials.Location) anyerror!void {
    switch (v) {
        .string => |text| try credentials.find(s, text, loc),
        .array => |items| {
            var child = loc;
            child.json_path = try std.mem.concat(s.i.r.a, u8, &.{ loc.json_path orelse "", "[]" });
            for (items.items) |item| try scanJSON(s, item, child);
        },
        .object => |obj| for (try spring.keys(s.i, obj)) |key| {
            var child = loc;
            const parent = loc.json_path orelse "";
            child.json_path = try std.mem.concat(s.i.r.a, u8, &.{ parent, if (parent.len > 0) "." else "", keyName(key) });
            const item = obj.get(key).?;
            try scanJSON(s, item, child);
            if (item == .string) {
                var name = key;
                if (std.ascii.eqlIgnoreCase(key, "token") or std.ascii.eqlIgnoreCase(key, "key")) {
                    var strong = false;
                    var parts = std.mem.tokenizeAny(u8, parent, ".[]");
                    while (parts.next()) |part| for ([_][]const u8{ "env", "environment", "credentials", "secrets", "auth", "authentication", "headers" }) |n| {
                        if (std.ascii.eqlIgnoreCase(part, n)) strong = true;
                    };
                    if (!strong) name = "" else if (std.ascii.eqlIgnoreCase(key, "key")) name = "api_key";
                }
                if (name.len > 0 and try credentials.named(s, name, item.string)) try credentials.add(s, "named_secret", item.string, key, child);
            }
        },
        else => {},
    }
}
pub const Stats = struct { bytes_read: u64 = 0, bytes_scanned: u64 = 0, records_skipped: usize = 0, json_records: usize = 0, read_complete: bool = false, complete: bool = false };
pub fn run(s: *spring.Scan, path: []const u8, credential: bool, usage: bool) !Stats {
    var result: Stats = .{};
    const st = std.Io.Dir.cwd().statFile(s.i.r.io, path, .{ .follow_symlinks = false }) catch {
        try s.problem(path, "cannot stat file");
        return result;
    };
    if (st.kind != .file) {
        try s.problem(path, "not a regular file; skipped");
        return result;
    }
    const f = std.Io.Dir.cwd().openFile(s.i.r.io, path, .{}) catch {
        try s.problem(path, "cannot read file");
        return result;
    };
    defer f.close(s.i.r.io);
    var buffer: [65536]u8 = undefined;
    var reader = f.reader(s.i.r.io, &buffer);
    var line: std.array_list.Managed(u8) = .init(s.i.r.a);
    defer line.deinit();
    var session: []const u8 = std.fs.path.stem(path);
    if (std.fs.path.dirname(path)) |logs_dir| if (std.mem.eql(u8, std.fs.path.basename(logs_dir), "logs")) {
        if (std.fs.path.dirname(logs_dir)) |sys_dir| if (std.mem.eql(u8, std.fs.path.basename(sys_dir), ".system_generated")) {
            if (std.fs.path.dirname(sys_dir)) |conv_dir| {
                const conv = std.fs.path.basename(conv_dir);
                if (conv.len > 0) session = conv;
            }
        };
    };
    var key: std.array_list.Managed(u8) = .init(s.i.r.a);
    defer key.deinit();
    var key_line: usize = 0;
    var line_no: usize = 0;
    while (!s.expired()) {
        line.clearRetainingCapacity();
        var oversized = false;
        var eof = false;
        while (true) {
            if (s.expired()) return result;
            const part = reader.interface.peekDelimiterInclusive('\n') catch |err| switch (err) {
                error.StreamTooLong => blk: {
                    const bytes = reader.interface.buffered();
                    break :blk bytes;
                },
                error.EndOfStream => blk: {
                    eof = true;
                    break :blk reader.interface.buffered();
                },
                else => {
                    try s.problem(path, "cannot read record");
                    return result;
                },
            };
            result.bytes_read += part.len;
            if (line.items.len + part.len <= 4 * 1024 * 1024 and !oversized) try line.appendSlice(part) else oversized = true;
            const newline = std.mem.endsWith(u8, part, "\n");
            reader.interface.toss(part.len);
            if (newline or eof) break;
        }
        if (line.items.len == 0 and !oversized and eof) {
            result.read_complete = !s.expired();
            break;
        }
        line_no += 1;
        if (oversized) {
            result.records_skipped += 1;
            try s.problem(path, "record exceeds 4 MiB; skipped");
        } else {
            result.bytes_scanned += line.items.len;
            var arena = std.heap.ArenaAllocator.init(s.i.r.a);
            defer arena.deinit();
            var local = s.i.r.*;
            local.a = arena.allocator();
            var decoded: ?V = local.json(V, line.items) catch null;
            var stamp: []const u8 = "";
            if (decoded) |*record| {
                result.json_records += 1;
                stamp = spring.string(spring.field(record.*, "timestamp"));
                if (stamp.len == 0) stamp = spring.string(spring.field(record.*, "created_at"));
                if (stamp.len == 0) stamp = spring.string(spring.field(spring.field(record.*, "message"), "timestamp"));
                const id = spring.string(spring.field(record.*, "sessionId"));
                if (id.len > 0) session = try s.i.r.a.dupe(u8, id);
                if (std.mem.eql(u8, spring.string(spring.field(record.*, "type")), "session")) {
                    const sid = spring.string(spring.field(record.*, "id"));
                    if (sid.len > 0) session = try s.i.r.a.dupe(u8, sid);
                }
                try prepare(&local, record, "");
            }
            if (credential) {
                const loc: credentials.Location = .{ .file = path, .line = line_no, .session_id = if (session.len > 0) session else null, .timestamp = if (stamp.len > 0) stamp else null };
                if (decoded) |record| try scanJSON(s, record, loc) else {
                    try credentials.find(s, line.items, loc);
                    if (std.mem.indexOf(u8, line.items, "-----BEGIN ") != null and std.mem.indexOf(u8, line.items, "PRIVATE KEY-----") != null) {
                        key.clearRetainingCapacity();
                        key_line = line_no;
                    }
                    if (key_line > 0) {
                        if (key.items.len + line.items.len < 1024 * 1024) try key.appendSlice(line.items) else {
                            try s.problem(path, "private key block exceeds limit");
                            key_line = 0;
                            key.clearRetainingCapacity();
                        }
                        if (std.mem.indexOf(u8, line.items, "-----END ") != null) {
                            var startloc = loc;
                            startloc.line = key_line;
                            try credentials.find(s, key.items, startloc);
                            key_line = 0;
                            key.clearRetainingCapacity();
                        }
                    }
                }
            }
            if (usage) if (decoded) |record| {
                const moment = @import("rfc3339.zig").timestamp(stamp) catch 0;
                if (moment >= s.since) try @import("spring_usage.zig").record(s, record, stamp);
            };
        }
        if (eof) {
            result.read_complete = !s.expired();
            break;
        }
    }
    result.complete = result.read_complete and result.records_skipped == 0;
    return result;
}
