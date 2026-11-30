// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Runtime = @import("runtime.zig").Runtime;
const intake = @import("intake.zig");
const Request = intake.Request;

pub const Draft = struct {
    path: []const u8,
    request: ?Request = null,
    keep: bool = false,
    pub fn deinit(d: *Draft, r: *Runtime) void {
        if (!d.keep) std.Io.Dir.cwd().deleteFile(r.io, d.path) catch {};
    }
    pub fn failed(d: *Draft, r: *Runtime, err: anyerror) error{ Reported, OutOfMemory } {
        d.keep = true;
        return r.fail("{s}; draft kept at {s}", .{ r.diagnostic orelse @import("errors.zig").reason(err), d.path });
    }
};
pub const Temporary = struct { path: []const u8, file: std.Io.File };
pub fn temporary(r: *Runtime) !Temporary {
    var random: [16]u8 = undefined;
    r.io.random(&random);
    const path = try r.path(&.{ r.env.get("TMPDIR") orelse "/tmp", try std.fmt.allocPrint(r.a, "jeeves-intake-{s}.txt", .{std.fmt.bytesToHex(random, .lower)}) });
    const file = std.Io.Dir.cwd().createFile(r.io, path, .{ .read = true, .exclusive = true, .permissions = .fromMode(0o600) }) catch |err| return r.failPath("open", path, err);
    return .{ .path = path, .file = file };
}
fn original(r: *Runtime, req: Request, project: []const u8) ![]const u8 {
    return std.fmt.allocPrint(r.a,
        \\# Fill in title and brief, then save and close the editor.
        \\# Leave this file unchanged, or leave title or brief empty, to cancel.
        \\# Lines starting with # are help and are removed, including the example below.
        \\
        \\# Mode: drive allows local work through review; track records the request for later.
        \\# Drop asks the manager to stop tracking an initiative. No mode allows public actions without a separate yes.
        \\mode: {s}
        \\
        \\# Title: write one line that names the task in the request list.
        \\title:
        \\
        \\# Project: optional absolute path, inferred from your current directory when possible.
        \\# Clear this field for no project. A project flag can also prefill it.
        \\project: {s}
        \\
        \\# Brief: free text from here to the end of the file. Keep the example commented.
        \\# Write for someone with no context: include the outcome, scope, acceptance checks, and links.
        \\brief:
        \\
        \\# Example of a filled-in request (help only; this example is never filed):
        \\# mode: drive
        \\# title: Add a search box to the local report viewer
        \\# project: /absolute/path/to/report-viewer
        \\# brief:
        \\# Outcome: Find a report by its title in the local viewer.
        \\# Scope: Add title search only. Do not change report storage or publish anything.
        \\# Acceptance: Matching reports appear as I type. Clearing search shows all reports.
        \\# Links: See docs/report-viewer.md in the project for the current page layout.
        \\
    , .{ if (req.drop) "drop" else if (req.track) "track" else "drive", project });
}
fn parseDraft(r: *Runtime, data: []const u8, initial: Request) !Request {
    var req = initial;
    var seen: std.StringHashMap(void) = .init(r.a);
    var brief: std.Io.Writer.Allocating = .init(r.a);
    var in_brief = false;
    var lines = std.mem.splitScalar(u8, data, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (std.mem.startsWith(u8, intake.trim(line), "#")) continue;
        if (in_brief) {
            try brief.writer.print("\n{s}", .{line});
            continue;
        }
        if (intake.trim(line).len == 0) continue;
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse return r.fail("invalid or duplicate field {s}", .{line});
        const key = intake.trim(line[0..colon]);
        const value = intake.trim(line[colon + 1 ..]);
        if (seen.contains(key)) return r.fail("invalid or duplicate field {s}", .{key});
        try seen.put(key, {});
        if (std.mem.eql(u8, key, "mode")) {
            if (!std.mem.eql(u8, value, "track") and !std.mem.eql(u8, value, "drive") and !std.mem.eql(u8, value, "drop")) return r.fail("mode must be track, drive or drop", .{});
            req.track = std.mem.eql(u8, value, "track");
            req.drive = std.mem.eql(u8, value, "drive");
            req.drop = std.mem.eql(u8, value, "drop");
        } else if (std.mem.eql(u8, key, "title")) req.title = value else if (std.mem.eql(u8, key, "project")) {
            req.project = value;
            req.no_project = value.len == 0;
        } else if (std.mem.eql(u8, key, "brief")) {
            in_brief = true;
            try brief.writer.writeAll(value);
        } else return r.fail("unknown field {s}", .{key});
    }
    for ([_][]const u8{ "mode", "title", "project", "brief" }) |key| if (!seen.contains(key)) return r.fail("missing field {s}", .{key});
    req.brief = intake.trim(brief.written());
    return req;
}
fn editorWords(r: *Runtime, value: []const u8) ![][]const u8 {
    var words: std.array_list.Managed([]const u8) = .init(r.a);
    var word: std.Io.Writer.Allocating = .init(r.a);
    var quote: u8 = 0;
    var started = false;
    var n: usize = 0;
    while (n < value.len) : (n += 1) {
        const c = value[n];
        const cp_len = std.unicode.utf8ByteSequenceLength(c) catch 1;
        const cp_end = @min(n + cp_len, value.len);
        const cp = std.unicode.utf8Decode(value[n..cp_end]) catch 0xfffd;
        if (c == '\\' and quote != '\'') {
            if (n + 1 == value.len) return r.fail("trailing backslash in editor command", .{});
            const next = value[n + 1];
            if (quote == '"' and std.mem.indexOfScalar(u8, "$`\"\\\n", next) == null) {
                try word.writer.writeByte(c);
                started = true;
                continue;
            }
            n += 1;
            if (next != '\n') {
                try word.writer.writeByte(next);
                started = true;
            }
        } else if (quote != 0) {
            if (c == quote) quote = 0 else try word.writer.writeByte(c);
        } else if (c == '\'' or c == '"') {
            quote = c;
            started = true;
        } else if (intake.space(cp)) {
            n = cp_end - 1;
            if (started) {
                try words.append(try r.a.dupe(u8, word.written()));
                word.clearRetainingCapacity();
                started = false;
            }
        } else {
            try word.writer.writeByte(c);
            started = true;
        }
    }
    if (quote != 0) return r.fail("unclosed quote in editor command", .{});
    if (started) try words.append(try r.a.dupe(u8, word.written()));
    if (words.items.len == 0 or words.items[0].len == 0) return r.fail("empty editor command", .{});
    return words.items;
}
pub fn collect(r: *Runtime, req: Request, prefill: []const u8) !Draft {
    if (@as(u3, @intFromBool(req.track)) + @intFromBool(req.drive) + @intFromBool(req.drop) > 1) return r.usage("choose exactly one of --track, --drive or --drop", .{});
    var editor = r.env.get("VISUAL") orelse "";
    if (intake.trim(editor).len == 0) editor = r.env.get("EDITOR") orelse "";
    if (intake.trim(editor).len == 0) return r.fail("set VISUAL or EDITOR to fill an intake request", .{});
    const argv = try editorWords(r, editor);
    const bytes = try original(r, req, prefill);
    const temp = try temporary(r);
    var draft: Draft = .{ .path = temp.path };
    errdefer draft.deinit(r);
    temp.file.writeStreamingAll(r.io, bytes) catch |err| {
        temp.file.close(r.io);
        return draft.failed(r, err);
    };
    temp.file.close(r.io);
    const command = try std.mem.concat(r.a, []const u8, &.{ argv, &.{draft.path} });
    const term = @import("transport.zig").runStreams(r, command, null, r.env, null, true) catch |err| return draft.failed(r, err);
    switch (term) {
        .exited => |code| if (code != 0) {
            _ = r.fail("editor failed: exit status {d}", .{code}) catch {};
            return draft.failed(r, error.Reported);
        },
        else => {
            _ = r.fail("editor failed: terminated", .{}) catch {};
            return draft.failed(r, error.Reported);
        },
    }
    const edited = (r.read(draft.path) catch |err| return draft.failed(r, err)) orelse return draft.failed(r, error.FileNotFound);
    if (std.mem.eql(u8, bytes, edited)) return draft;
    const result = parseDraft(r, edited, req) catch |err| return draft.failed(r, err);
    if (intake.trim(result.title).len != 0 and intake.trim(result.brief).len != 0) draft.request = result;
    return draft;
}
