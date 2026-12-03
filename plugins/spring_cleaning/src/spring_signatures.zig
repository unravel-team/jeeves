// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const spring = @import("spring_clean.zig");
const V = spring.V;
pub fn identity(s: *spring.Scan, path: []const u8) ![]const u8 {
    return std.Io.Dir.cwd().realPathFileAlloc(s.i.r.io, path, s.i.r.a) catch try s.i.r.path(&.{path});
}
pub fn system(s: *spring.Scan, path: []const u8) !bool {
    const p = try identity(s, path);
    for ([_][]const u8{ "/System/", "/usr/bin/", "/usr/sbin/", "/usr/libexec/", "/bin/", "/sbin/" }) |prefix| if (std.mem.startsWith(u8, p, prefix)) {
        return true;
    };
    return false;
}
const Task = struct {
    i: spring.Instance,
    program: []const u8,
    deadline: i128,
    team: [65536]u8 = undefined,
    len: usize = 0,
    timeout: bool = false,
    fn run(t: *Task) std.Io.Cancelable!void {
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        var r = t.i.r.*;
        r.a = arena.allocator();
        var i = t.i;
        i.r = &r;
        const result = spring.capture(i, &.{ "codesign", "-dv", "--verbose=2", t.program }, i.root, @min(t.deadline, spring.clock(i) + 2000000000), true) catch |err| {
            t.timeout = err == error.Timeout;
            return;
        };
        if (result.term != .exited or result.term.exited != 0) return;
        var team: []const u8 = "unknown";
        var lines = std.mem.splitScalar(u8, result.stderr, '\n');
        while (lines.next()) |line| if (std.mem.startsWith(u8, line, "TeamIdentifier=")) {
            const text = std.mem.trim(u8, line[15..], " \t\r\n");
            if (text.len > 0) team = text;
        };
        if ((std.mem.eql(u8, team, "unknown") or std.mem.eql(u8, team, "not set")) and std.mem.indexOf(u8, result.stderr, "Authority=Apple Root CA") != null) team = "Apple";
        t.len = @min(team.len, t.team.len);
        @memcpy(t.team[0..t.len], team[0..t.len]);
    }
};
pub fn run(s: *spring.Scan, rows: []V) ![]V {
    var programs = std.StringHashMap(usize).init(s.i.r.a);
    var tasks: std.array_list.Managed(Task) = .init(s.i.r.a);
    for (rows) |row| {
        const kind = spring.string(spring.field(row, "kind"));
        if (!(std.mem.eql(u8, kind, "launch_service") or std.mem.eql(u8, kind, "flagged_user_process")) or spring.field(row, "program_exists") != .bool or !spring.field(row, "program_exists").bool) continue;
        const p = try identity(s, spring.string(spring.field(row, "program")));
        if (programs.contains(p)) continue;
        try programs.put(p, tasks.items.len);
        try tasks.append(.{ .i = s.i, .program = p, .deadline = s.deadline });
    }
    const p = try spring.program(s, "codesign");
    if (tasks.items.len > 0 and !p.exists) {
        try s.problem("codesign", "signing tool unavailable; publishers remain unknown");
        s.errors.items[s.errors.items.len - 1].count = tasks.items.len;
    } else {
        var timeouts: usize = 0;
        const Pool = struct {
            tasks: []Task,
            next: std.atomic.Value(usize) = .init(0),
            fn work(pool: *@This()) std.Io.Cancelable!void {
                while (true) {
                    const n = pool.next.fetchAdd(1, .monotonic);
                    if (n >= pool.tasks.len) return;
                    try Task.run(&pool.tasks[n]);
                }
            }
        };
        var pool: Pool = .{ .tasks = tasks.items };
        var group: std.Io.Group = .init;
        defer group.cancel(s.i.r.io);
        for (0..@min(4, tasks.items.len)) |_| try group.concurrent(s.i.r.io, Pool.work, .{&pool});
        try group.await(s.i.r.io);
        for (tasks.items) |t| {
            if (t.timeout) timeouts += 1;
        }
        if (timeouts > 0) {
            try s.problem("codesign", "signature inspections timed out or exceeded the section budget; publishers remain unknown");
            s.errors.items[s.errors.items.len - 1].count = timeouts;
        }
    }
    var out: std.array_list.Managed(V) = .init(s.i.r.a);
    for (rows) |row_| {
        var row = row_;
        const kind = spring.string(spring.field(row, "kind"));
        if (std.mem.eql(u8, kind, "launch_service") or std.mem.eql(u8, kind, "flagged_user_process")) {
            var team: []const u8 = "unknown";
            const exists = spring.field(row, "program_exists");
            if (exists == .bool and exists.bool) {
                const path = try identity(s, spring.string(spring.field(row, "program")));
                if (programs.get(path)) |n| {
                    const t = &tasks.items[n];
                    if (t.len > 0) team = t.team[0..t.len];
                }
                if (std.mem.eql(u8, team, "unknown") or std.mem.eql(u8, team, "not set")) try spring.appendFlag(s.i, &row, "unsigned_or_unknown_publisher");
            }
            try spring.maps.put(s.i, &row, "signing_team", team);
            if (std.mem.eql(u8, kind, "flagged_user_process") and spring.field(row, "flags").array.items.len == 0) continue;
        }
        try out.append(row);
    }
    return out.items;
}
