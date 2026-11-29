// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const spring = @import("spring_clean.zig");
const walk = @import("spring_walk.zig");
pub const Summary = struct { budget_seconds: f64, files_total: usize = 0, files_attempted: usize = 0, files_scanned: usize = 0, files_read: usize = 0, files_incomplete: usize = 0, bytes_total: u64 = 0, bytes_read: u64 = 0, bytes_scanned: u64 = 0, records_skipped: usize = 0, json_records: usize = 0, discovery_complete: bool = false, complete: bool = false, read_complete: bool = false, read_status: []const u8 = "partial" };
const Source = struct { path: []const u8, size: u64, modified: i128, history: bool };
const Discovery = struct {
    files: std.array_list.Managed(Source),
    seen: std.StringHashMap(void),
    fn visit(d: *Discovery, entry: spring.Entry) !void {
        if (entry.stat.kind != .file or !(std.mem.endsWith(u8, entry.name, ".jsonl") or std.mem.endsWith(u8, entry.name, ".json")) or d.seen.contains(entry.path)) return;
        try d.seen.put(entry.path, {});
        try d.files.append(.{ .path = entry.path, .size = entry.stat.size, .modified = entry.stat.mtime.nanoseconds, .history = false });
    }
};
const Result = struct {
    arena: std.heap.ArenaAllocator,
    runtime: @import("runtime.zig").Runtime = undefined,
    scan: spring.Scan = undefined,
    errors: std.array_list.Managed(spring.Problem) = undefined,
    stats: ?@import("spring_transcripts.zig").Stats = null,
    failure: ?anyerror = null,
};
const Jobs = struct {
    parent: *spring.Scan,
    files: []Source,
    results: []Result,
    next: std.atomic.Value(usize) = .init(0),
    credentials: bool,
    usage: bool,
    fn worker(j: *Jobs) void {
        while (true) {
            const index = j.next.fetchAdd(1, .monotonic);
            if (index >= j.files.len or j.parent.expired()) return;
            const result = &j.results[index];
            result.runtime = j.parent.i.r.*;
            result.runtime.a = result.arena.allocator();
            result.errors = .init(result.runtime.a);
            result.scan = j.parent.*;
            result.scan.i.r = &result.runtime;
            result.scan.errors = &result.errors;
            result.scan.usage = .init(result.runtime.a);
            result.scan.secrets = .init(result.runtime.a);
            result.stats = @import("spring_transcripts.zig").run(&result.scan, j.files[index].path, j.credentials, j.usage and !j.files[index].history) catch |err| {
                result.failure = err;
                return;
            };
        }
    }
};
fn copyOptional(s: *spring.Scan, text: ?[]const u8) !?[]const u8 {
    return if (text) |t| try s.i.r.a.dupe(u8, t) else null;
}
fn merge(s: *spring.Scan, local: *spring.Scan) !void {
    const a = s.i.r.a;
    for (local.errors.items) |err| try s.errors.append(.{ .section = err.section, .source = try a.dupe(u8, err.source), .message = try a.dupe(u8, err.message), .count = err.count });
    var usage = local.usage.iterator();
    while (usage.next()) |entry| {
        const current = try s.usage.getOrPut(try a.dupe(u8, entry.key_ptr.*));
        if (!current.found_existing) current.value_ptr.* = .{};
        current.value_ptr.count += entry.value_ptr.count;
        if (entry.value_ptr.last_used) |stamp| if (current.value_ptr.last_used == null or std.mem.lessThan(u8, current.value_ptr.last_used.?, stamp)) {
            current.value_ptr.last_used = try a.dupe(u8, stamp);
        };
    }
    var secrets = local.secrets.iterator();
    while (secrets.next()) |entry| {
        const incoming = entry.value_ptr.*;
        const current = try s.secrets.getOrPut(try a.dupe(u8, entry.key_ptr.*));
        if (!current.found_existing) {
            const finding = try a.create(@import("spring_credentials.zig").Finding);
            finding.* = .{ .type = incoming.type, .fingerprint = try a.dupe(u8, incoming.fingerprint), .locations = .init(a), .seen = .init(a) };
            current.value_ptr.* = finding;
        }
        const finding = current.value_ptr.*;
        finding.count += incoming.count;
        if (std.mem.eql(u8, finding.provider_guess, "unknown")) finding.provider_guess = incoming.provider_guess;
        if (finding.first_seen == null or (incoming.first_seen != null and std.mem.lessThan(u8, incoming.first_seen.?, finding.first_seen.?))) finding.first_seen = try copyOptional(s, incoming.first_seen);
        if (incoming.last_seen != null and (finding.last_seen == null or std.mem.lessThan(u8, finding.last_seen.?, incoming.last_seen.?))) finding.last_seen = try copyOptional(s, incoming.last_seen);
        var names: std.array_list.Managed([]const u8) = .init(a);
        try names.appendSlice(finding.variable_names orelse &.{});
        for (incoming.variable_names orelse &.{}) |name| {
            var found = false;
            for (names.items) |existing| if (std.mem.eql(u8, name, existing)) {
                found = true;
            };
            if (!found) try names.append(try a.dupe(u8, name));
        }
        if (names.items.len > 0) finding.variable_names = names.items;
        for (incoming.locations.items) |loc| {
            if (finding.locations.items.len == 5) break;
            var copy = loc;
            copy.file = try a.dupe(u8, loc.file);
            copy.session_id = try copyOptional(s, loc.session_id);
            copy.timestamp = try copyOptional(s, loc.timestamp);
            copy.json_path = try copyOptional(s, loc.json_path);
            try finding.locations.append(copy);
        }
    }
}
pub fn run(s: *spring.Scan, budget: f64, credentials: bool, usage: bool) !Summary {
    var summary: Summary = .{ .budget_seconds = budget };
    const before = s.errors.items.len;
    var d: Discovery = .{ .files = .init(s.i.r.a), .seen = .init(s.i.r.a) };
    var roots: std.array_list.Managed([]const u8) = .init(s.i.r.a);
    for ([_][]const u8{ ".claude/projects", ".pi/agent/sessions", ".codex/sessions", ".cursor/chats", ".gemini/tmp", ".gemini/antigravity-cli/brain" }) |rel| try roots.append(try s.path(rel));
    try walk.agents(s, roots.items, &d, Discovery.visit);
    if (credentials) for ([_][]const u8{ ".zsh_history", ".bash_history", ".local/share/fish/fish_history" }) |rel| {
        if (s.expired()) break;
        const path = try s.path(rel);
        const st = std.Io.Dir.cwd().statFile(s.i.r.io, path, .{ .follow_symlinks = false }) catch |err| {
            if (err != error.FileNotFound) try s.problem(path, "cannot stat history source");
            continue;
        };
        if (st.kind != .file) {
            try s.problem(path, "history source is not a regular file; skipped");
            continue;
        }
        if (!d.seen.contains(path)) {
            try d.seen.put(path, {});
            try d.files.append(.{ .path = path, .size = st.size, .modified = st.mtime.nanoseconds, .history = true });
        }
    };
    summary.files_total = d.files.items.len;
    for (d.files.items) |f| summary.bytes_total += f.size;
    summary.discovery_complete = s.errors.items.len == before and !s.expired();
    std.mem.sort(Source, d.files.items, {}, struct {
        fn less(_: void, a: Source, b: Source) bool {
            return if (a.modified == b.modified) std.mem.lessThan(u8, a.path, b.path) else a.modified > b.modified;
        }
    }.less);
    const results = try s.i.r.a.alloc(Result, d.files.items.len);
    for (results) |*result| result.* = .{ .arena = .init(std.heap.page_allocator) };
    defer for (results) |*result| result.arena.deinit();
    var jobs: Jobs = .{ .parent = s, .files = d.files.items, .results = results, .credentials = credentials, .usage = usage };
    var group: std.Io.Group = .init;
    defer group.cancel(s.i.r.io);
    for (0..4) |_| try group.concurrent(s.i.r.io, Jobs.worker, .{&jobs});
    try group.await(s.i.r.io);
    // Workers finish independently; merge by discovery priority so the retained
    // locations and provider guesses do not depend on thread scheduling.
    for (d.files.items, results) |f, *result| {
        if (result.failure) |err| return err;
        const stats = result.stats orelse continue;
        const errors_before = s.errors.items.len;
        try merge(s, &result.scan);
        summary.files_attempted += 1;
        if (stats.read_complete) summary.files_read += 1;
        summary.bytes_read += stats.bytes_read;
        summary.bytes_scanned += stats.bytes_scanned;
        summary.records_skipped += stats.records_skipped;
        summary.json_records += stats.json_records;
        if (stats.complete and s.errors.items.len == errors_before) summary.files_scanned += 1 else {
            summary.files_incomplete += 1;
            if (s.errors.items.len == errors_before and !s.expired()) try s.problem(f.path, "transcript source could not be fully scanned");
        }
    }
    summary.read_complete = summary.discovery_complete and summary.files_read == summary.files_total and !s.expired();
    if (summary.read_complete) summary.read_status = if (summary.records_skipped > 0) "complete_with_skips" else "complete";
    summary.complete = summary.discovery_complete and summary.files_scanned == summary.files_total and summary.files_incomplete == 0 and !s.expired();
    return summary;
}
