// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
pub const Instance = @import("instance.zig").Instance;
pub const V = std.json.Value;
pub const field = @import("session_extract.zig").field;
pub const string = @import("session_extract.zig").string;
pub const maps = @import("workspaces.zig");
pub const vcs = @import("vcs.zig");
pub const Options = struct { section: []const u8 = "", since: f64 = 7776000, credential_budget: f64 = 600 };
pub const Problem = struct {
    section: []const u8,
    source: []const u8,
    message: []const u8,
    count: usize = 0,
    pub fn jsonStringify(v: Problem, j: *std.json.Stringify) !void {
        try j.beginObject();
        inline for (.{ "section", "source", "message" }) |name| {
            try j.objectField(name);
            try j.write(@field(v, name));
        }
        if (v.count > 0) {
            try j.objectField("count");
            try j.write(v.count);
        }
        try j.endObject();
    }
};
pub const Usage = struct { count: usize = 0, last_used: ?[]const u8 = null, status: []const u8 = "", records_skipped: ?usize = null };
pub const Entry = struct { path: []const u8, name: []const u8, stat: std.Io.File.Stat };
pub const Scan = struct {
    i: Instance,
    home: []const u8,
    tree: []const u8,
    section: []const u8,
    since: i128,
    deadline: i128,
    errors: *std.array_list.Managed(Problem),
    usage: std.StringHashMap(Usage),
    secrets: std.StringHashMap(*@import("spring_credentials.zig").Finding),
    pub fn init(i: Instance, home: []const u8, tree: []const u8, section: []const u8, since: i128, errors: *std.array_list.Managed(Problem), seconds: f64) Scan {
        return .{ .i = i, .home = home, .tree = tree, .section = section, .since = since, .deadline = clock(i) + @as(i128, @intFromFloat(seconds * 1e9)), .errors = errors, .usage = .init(i.r.a), .secrets = .init(i.r.a) };
    }
    pub fn expired(s: *Scan) bool {
        return clock(s.i) >= s.deadline;
    }
    pub fn path(s: *Scan, rel: []const u8) ![]const u8 {
        return s.i.r.path(&.{ s.home, rel });
    }
    pub fn problem(s: *Scan, source: []const u8, message: []const u8) !void {
        try s.errors.append(.{ .section = s.section, .source = try @import("spring_credentials.zig").safe(s.i.r, source), .message = message });
    }
    pub fn command(s: *Scan, args: []const []const u8) !?[]const u8 {
        const result = capture(s.i, args, s.i.root, @min(s.deadline, clock(s.i) + 2000000000), false) catch {
            try s.problem(args[0], "command unavailable, failed, timed out or exceeded output limit");
            return null;
        };
        if (result.term != .exited or result.term.exited != 0) {
            try s.problem(args[0], "command unavailable, failed, timed out or exceeded output limit");
            return null;
        }
        return result.stdout;
    }
    pub fn jsonFile(s: *Scan, path_: []const u8) !?V {
        const st = std.Io.Dir.cwd().statFile(s.i.r.io, path_, .{ .follow_symlinks = false }) catch |err| {
            if (err != error.FileNotFound) try s.problem(path_, "cannot stat file");
            return null;
        };
        if (st.kind != .file) {
            try s.problem(path_, "not a regular file; skipped");
            return null;
        }
        if (st.size > 4 * 1024 * 1024) {
            try s.problem(path_, "invalid or oversized JSON configuration");
            return null;
        }
        const bytes = s.i.r.read(path_) catch {
            try s.problem(path_, "cannot read file");
            return null;
        };
        if (bytes == null or bytes.?.len == 0) return null;
        const v = s.i.r.json(V, bytes.?) catch {
            try s.problem(path_, "invalid or oversized JSON configuration");
            return null;
        };
        if (v != .object) {
            try s.problem(path_, "invalid or oversized JSON configuration");
            return null;
        }
        return v;
    }
    pub fn use(s: *Scan, key: []const u8, stamp: []const u8) !void {
        const entry = try s.usage.getOrPut(try s.i.r.a.dupe(u8, key));
        if (!entry.found_existing) entry.value_ptr.* = .{};
        entry.value_ptr.count += 1;
        if (entry.value_ptr.last_used == null or std.mem.lessThan(u8, entry.value_ptr.last_used.?, stamp)) entry.value_ptr.last_used = try s.i.r.a.dupe(u8, stamp);
    }
};
pub fn clock(i: Instance) i128 {
    return std.Io.Timestamp.now(i.r.io, .awake).nanoseconds;
}
pub fn capture(i: Instance, args: []const []const u8, cwd: []const u8, deadline: i128, signing: bool) !std.process.RunResult {
    return captureInput(i, args, cwd, deadline, signing, null);
}
pub fn captureInput(i: Instance, args: []const []const u8, cwd: []const u8, deadline: i128, signing: bool, input: ?[]const u8) !std.process.RunResult {
    if (clock(i) >= deadline) return error.Timeout;
    var env = try @import("process.zig").cleanEnv(i.r);
    try env.put("GOTOOLCHAIN", "local");
    try env.put("HOMEBREW_NO_AUTO_UPDATE", "1");
    try env.put("HOMEBREW_NO_ANALYTICS", "1");
    try env.put("GIT_OPTIONAL_LOCKS", "0");
    for ([_][]const u8{ "GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR", "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES" }) |name| _ = env.swapRemove(name);
    const Race = union(enum) { result: anyerror!std.process.RunResult, timeout: std.Io.Cancelable!void };
    var buffer: [2]Race = undefined;
    var select = std.Io.Select(Race).init(i.r.io, &buffer);
    defer select.cancelDiscard();
    try select.concurrent(.timeout, std.Io.sleep, .{ i.r.io, std.Io.Duration.fromNanoseconds(@intCast(deadline - clock(i))), .awake });
    select.async(.result, @import("child.zig").runCapturedInput, .{ i.r.a, i.r.io, std.process.RunOptions{ .argv = args, .cwd = .{ .path = cwd }, .environ_map = &env, .stdout_limit = .limited(2 * 1024 * 1024), .stderr_limit = .limited(if (signing) 64 * 1024 else 2 * 1024 * 1024) }, input });
    return switch (try select.await()) {
        .result => |v| try v,
        .timeout => error.Timeout,
    };
}
pub fn keys(i: Instance, object: std.json.ObjectMap) ![][]const u8 {
    const names = try i.r.a.dupe([]const u8, object.keys());
    std.mem.sort([]const u8, names, {}, vcs.less);
    return names;
}
pub fn appendFlag(i: Instance, row: *V, flag: []const u8) !void {
    var flags = row.object.getPtr("flags").?;
    _ = i;
    try flags.array.append(.{ .string = flag });
}
pub fn program(s: *Scan, command_: []const u8) !struct { path: []const u8, exists: bool } {
    if (command_.len == 0) return .{ .path = "", .exists = false };
    const expanded = try @import("instance.zig").resolvePath(s.i.r, s.i.root, command_);
    if (std.fs.path.isAbsolute(command_) or std.mem.startsWith(u8, command_, "~/")) {
        const st = std.Io.Dir.cwd().statFile(s.i.r.io, expanded, .{}) catch return .{ .path = expanded, .exists = false };
        return .{ .path = expanded, .exists = st.kind == .file };
    }
    const p = try @import("process.zig").lookPath(s.i.r, command_);
    std.Io.Dir.cwd().access(s.i.r.io, p, .{ .execute = true }) catch return .{ .path = command_, .exists = false };
    return .{ .path = p, .exists = true };
}
pub fn duration(text: []const u8) !f64 {
    var pos: usize = 0;
    var total: u64 = 0;
    const limit: u64 = 1 << 63;
    var sign: f64 = 1;
    if (text.len > 0 and (text[0] == '-' or text[0] == '+')) {
        if (text[0] == '-') sign = -1;
        pos = 1;
    }
    if (pos == text.len) return error.InvalidDuration;
    if (std.mem.eql(u8, text[pos..], "0")) return 0;
    while (pos < text.len) {
        const start = pos;
        var integer: u64 = 0;
        while (pos < text.len and std.ascii.isDigit(text[pos])) : (pos += 1) {
            if (integer > limit / 10) return error.InvalidDuration;
            integer = integer * 10 + text[pos] - '0';
            if (integer > limit) return error.InvalidDuration;
        }
        const pre = pos > start;
        var fraction: u64 = 0;
        var scale: f64 = 1;
        var post = false;
        if (pos < text.len and text[pos] == '.') {
            pos += 1;
            var overflow = false;
            while (pos < text.len and std.ascii.isDigit(text[pos])) : (pos += 1) {
                post = true;
                if (overflow) continue;
                if (fraction > (limit - 1) / 10) {
                    overflow = true;
                    continue;
                }
                const next = fraction * 10 + text[pos] - '0';
                if (next > limit) {
                    overflow = true;
                    continue;
                }
                fraction = next;
                scale *= 10;
            }
        }
        if (!pre and !post) return error.InvalidDuration;
        var unit: u64 = 0;
        for ([_][]const u8{ "ns", "us", "µs", "μs", "ms", "s", "m", "h" }, [_]u64{ 1, 1000, 1000, 1000, 1000000, 1000000000, 60000000000, 3600000000000 }) |name, factor| if (std.mem.startsWith(u8, text[pos..], name)) {
            pos += name.len;
            unit = factor;
            break;
        };
        if (unit == 0) return error.InvalidDuration;
        if (integer > limit / unit) return error.InvalidDuration;
        const nanos = integer * unit + @as(u64, @intFromFloat(@as(f64, @floatFromInt(fraction)) * (@as(f64, @floatFromInt(unit)) / scale)));
        if (nanos > limit or total > limit - nanos) return error.InvalidDuration;
        total += nanos;
    }
    if (sign > 0 and total == limit) return error.InvalidDuration;
    return sign * @as(f64, @floatFromInt(total)) / 1e9;
}
pub fn run(i: Instance, o: Options) !V {
    const names = [_][]const u8{ "processes", "mcp_servers", "skills", "credentials", "other" };
    if (o.section.len > 0) {
        var valid = false;
        for (names) |n| {
            if (std.mem.eql(u8, n, o.section)) valid = true;
        }
        if (!valid) return i.r.fail("unknown spring-clean section", .{});
    }
    if (o.since <= 0) return i.r.fail("since must be a positive duration", .{});
    if (o.credential_budget <= 0) return i.r.fail("credential-budget must be a positive duration", .{});
    const tree = try vcs.repositoryTree(i);
    const home = i.r.env.get("HOME") orelse return i.r.fail("HOME is required", .{});
    const now = std.Io.Timestamp.now(i.r.io, .real).nanoseconds;
    const since = now - @as(i128, @intFromFloat(o.since * 1e9));
    var errors: std.array_list.Managed(Problem) = .init(i.r.a);
    var sections: V = .{ .object = .empty };
    var summaries: V = .{ .object = .empty };
    var s = Scan.init(i, home, tree, "", since, &errors, 30);
    for (names) |name| {
        if (std.mem.eql(u8, name, "credentials") or (o.section.len > 0 and !std.mem.eql(u8, o.section, name))) continue;
        s.section = name;
        s.deadline = clock(i) + 30000000000;
        const rows = if (std.mem.eql(u8, name, "processes")) try @import("spring_processes.zig").run(&s) else if (std.mem.eql(u8, name, "other")) try @import("spring_other.zig").run(&s) else if (std.mem.eql(u8, name, "skills")) try @import("spring_agents.zig").skills(&s) else try @import("spring_agents.zig").mcp(&s);
        for (rows) |*row| @import("json_order.zig").object(row);
        try sections.object.put(i.r.a, name, .{ .array = .fromOwnedSlice(i.r.a, rows) });
        if (s.expired()) try s.problem(name, "section time budget exhausted; inventory is partial");
    }
    const credentials = o.section.len == 0 or std.mem.eql(u8, o.section, "credentials");
    const usage = o.section.len == 0 or std.mem.eql(u8, o.section, "mcp_servers") or std.mem.eql(u8, o.section, "skills");
    if (credentials or usage) {
        s.section = "transcripts";
        s.deadline = clock(i) + @as(i128, @intFromFloat(o.credential_budget * 1e9));
        const summary = try @import("spring_coverage.zig").run(&s, o.credential_budget, credentials, usage);
        if (s.expired()) try s.problem("transcripts", "transcript time budget exhausted; usage and credential evidence are partial");
        if (credentials) {
            s.deadline = clock(i) + 30000000000;
            try @import("spring_repository.zig").annotate(&s);
            try summaries.object.put(i.r.a, "credentials", try @import("json_order.zig").record(i.r.a, summary));
            try maps.put(i, &sections, "credentials", try @import("spring_credentials.zig").rows(&s));
        }
        if (usage) {
            try summaries.object.put(i.r.a, "transcripts", try @import("json_order.zig").record(i.r.a, summary));
            for ([_][]const u8{ "mcp_servers", "skills" }) |name| if (sections.object.getPtr(name)) |rows_| {
                try @import("spring_usage.zig").annotate(&s, rows_, name, summary.read_complete, summary.records_skipped);
            };
        }
    }
    @import("json_order.zig").object(&sections);
    @import("json_order.zig").object(&summaries);
    const out = .{ .generated = try @import("session_learning.zig").formatTime(i.r, @intCast(@divFloor(now, 1000000000))), .since = try @import("session_learning.zig").formatTime(i.r, @intCast(@divFloor(since, 1000000000))), .sections = sections, .summaries = summaries, .errors = errors.items };
    const encoded = try std.json.Stringify.valueAlloc(i.r.a, out, .{});
    // Go decodes the redacted report into any, converting every object to a map.
    // Match that final boundary, including summaries and nested item records.
    return i.r.json(V, try @import("spring_credentials.zig").safe(i.r, encoded));
}
