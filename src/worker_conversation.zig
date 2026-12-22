// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Runtime = @import("runtime.zig").Runtime;
const Receipt = @import("workers.zig").Receipt;
const eql = std.mem.eql;
const Str = []const u8;

// Never search a session store. Each adapter has exactly one locator.
pub fn verified(r: *Runtime, rec: Receipt) bool {
    const guard = r.guardDiagnostic();
    defer guard.deinit();
    return check(r, rec) catch false;
}

fn canonical(r: *Runtime, path: Str, expected: Str) bool {
    if (!std.fs.path.isAbsolute(path)) return false;
    const real = std.Io.Dir.cwd().realPathFileAlloc(r.io, path, r.a) catch return false;
    return eql(u8, real, expected);
}

fn check(r: *Runtime, rec: Receipt) !bool {
    const native = rec.native orelse return false;
    const id = native.id;
    if (id.len == 0 or id[0] == '-' or !canonical(r, rec.cwd, rec.cwd)) return false;
    for (id) |c| if (!std.ascii.isAlphanumeric(c) and c != '-' and c != '_') return false;
    const pi = eql(u8, rec.agent.program, "pi");
    const agy = eql(u8, rec.agent.program, "agy");
    if (!agy and !eql(u8, id, rec.agent_session_id)) return false;
    const home = r.env.get("HOME") orelse return false;
    var path = native.path;
    if (agy) {
        if (native.source != .environment or !eql(u8, native.cwd orelse "", rec.cwd)) return false;
        const app = r.env.get("ANTIGRAVITY_APP_DATA_DIR") orelse try r.path(&.{ home, ".gemini/antigravity-cli" });
        path = try r.path(&.{ app, "brain", id, ".system_generated/logs/transcript.jsonl" });
    } else if (!pi) {
        if (!eql(u8, rec.agent.program, "claude") or id.len != 36) return false;
        for (id, 0..) |c, j| switch (j) {
            8, 13, 18, 23 => if (c != '-') return false,
            else => if (!std.ascii.isHex(c)) return false,
        };
        const project = try r.a.dupe(u8, rec.cwd);
        for (project) |*c| if (!std.ascii.isAlphanumeric(c.*)) {
            c.* = '-';
        };
        const root = r.env.get("CLAUDE_CONFIG_DIR") orelse try r.path(&.{ home, ".claude" });
        path = try r.path(&.{ root, "projects", project, try std.mem.concat(r.a, u8, &.{ id, ".jsonl" }) });
    }
    if (native.path.len != 0 and !eql(u8, native.path, path)) return false;
    if (!std.fs.path.isAbsolute(path) or (try std.Io.Dir.cwd().statFile(r.io, path, .{ .follow_symlinks = false })).kind != .file) return false;
    const a = std.heap.smp_allocator;
    const bytes = try std.Io.Dir.cwd().readFileAlloc(r.io, path, a, .unlimited);
    defer a.free(bytes);
    var lines = std.mem.tokenizeScalar(u8, bytes, '\n');
    var first = true;
    var history = false;
    while (lines.next()) |line| {
        const Entry = struct { type: Str = "", id: Str = "", cwd: Str = "", sessionId: Str = "", conversationId: Str = "" };
        const parsed = try std.json.parseFromSlice(Entry, a, line, .{ .ignore_unknown_fields = true });
        defer parsed.deinit();
        const entry = parsed.value;
        if (pi) {
            if (first) {
                if (!eql(u8, entry.type, "session") or !eql(u8, entry.id, id) or !canonical(r, entry.cwd, rec.cwd)) return false;
            } else if (eql(u8, entry.type, "session") or entry.type.len == 0) return false;
            history = history or eql(u8, entry.type, "message");
        } else {
            const key = if (agy) entry.conversationId else entry.sessionId;
            if (key.len != 0 and !eql(u8, key, id)) return false;
            if (entry.cwd.len != 0 and !eql(u8, entry.cwd, rec.cwd) and !canonical(r, entry.cwd, rec.cwd)) return false;
            if (agy) {
                history = history or eql(u8, entry.type, "USER_INPUT") or eql(u8, entry.type, "PLANNER_RESPONSE");
            } else if (eql(u8, entry.type, "user") or eql(u8, entry.type, "assistant")) {
                if (key.len == 0 or entry.cwd.len == 0) return false;
                history = true;
            }
        }
        first = false;
    }
    return history;
}
