// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const spring = @import("spring_clean.zig");
const V = spring.V;
const field = spring.field;
const string = spring.string;
fn fields(s: *spring.Scan, text: []const u8) ![][]const u8 {
    var result: std.array_list.Managed([]const u8) = .init(s.i.r.a);
    var it = std.mem.tokenizeAny(u8, text, " \t\r\n");
    while (it.next()) |part| try result.append(part);
    return result.items;
}
fn xmlText(s: *spring.Scan, text: []const u8) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(s.i.r.a);
    var pos: usize = 0;
    while (pos < text.len) {
        if (text[pos] == '&') if (std.mem.indexOfScalarPos(u8, text, pos, ';')) |end| {
            const entity = text[pos + 1 .. end];
            var decoded = false;
            for ([_][]const u8{ "amp", "lt", "gt", "quot", "apos" }, [_]u8{ '&', '<', '>', '"', '\'' }) |name, c| if (std.mem.eql(u8, entity, name)) {
                try out.writer.writeByte(c);
                decoded = true;
                break;
            };
            if (!decoded and std.mem.startsWith(u8, entity, "#")) {
                const hex = std.mem.startsWith(u8, entity, "#x");
                const point = std.fmt.parseInt(u21, entity[if (hex) 2 else 1..], if (hex) 16 else 10) catch 0;
                var buffer: [4]u8 = undefined;
                const len = std.unicode.utf8Encode(point, &buffer) catch 0;
                if (point > 0 and len > 0) {
                    try out.writer.writeAll(buffer[0..len]);
                    decoded = true;
                }
            }
            if (decoded) {
                pos = end + 1;
                continue;
            }
        };
        try out.writer.writeByte(text[pos]);
        pos += 1;
    }
    return out.written();
}
fn plist(s: *spring.Scan, text: []const u8) !V {
    const json = s.i.r.json(V, text) catch null;
    if (json) |v| if (v == .object) {
        return v;
    };
    var out: V = .{ .object = .empty };
    var rest = text;
    var depth: usize = 0;
    var key: []const u8 = "";
    while (std.mem.indexOfScalar(u8, rest, '<')) |at| {
        rest = rest[at + 1 ..];
        if (std.mem.startsWith(u8, rest, "!--")) {
            const end = std.mem.indexOf(u8, rest, "-->") orelse break;
            rest = rest[end + 3 ..];
            continue;
        }
        const end = std.mem.indexOfScalar(u8, rest, '>') orelse break;
        const closing = std.mem.startsWith(u8, rest, "/");
        const tag = std.mem.trim(u8, rest[0..end], " \t\r\n/");
        const name = tag[0..(std.mem.indexOfAny(u8, tag, " \t\r\n") orelse tag.len)];
        const self_closing = end > 0 and rest[end - 1] == '/';
        rest = rest[end + 1 ..];
        if (std.mem.eql(u8, name, "dict")) {
            if (closing) {
                depth -|= 1;
            } else if (!self_closing) {
                depth += 1;
            }
            continue;
        }
        if (closing or depth != 1) continue;
        if (std.mem.eql(u8, name, "key") or std.mem.eql(u8, name, "string")) {
            const terminator = if (std.mem.eql(u8, name, "key")) "</key>" else "</string>";
            const finish = if (self_closing) 0 else std.mem.indexOf(u8, rest, terminator) orelse break;
            const value_ = try xmlText(s, rest[0..finish]);
            if (std.mem.eql(u8, name, "key")) key = value_ else if (key.len > 0) {
                try out.object.put(s.i.r.a, key, .{ .string = value_ });
                key = "";
            }
            if (!self_closing) rest = rest[finish + terminator.len ..];
        } else if (std.mem.eql(u8, name, "array") and std.mem.eql(u8, key, "ProgramArguments") and !self_closing) {
            const finish = std.mem.indexOf(u8, rest, "</array>") orelse break;
            const array = rest[0..finish];
            if (std.mem.indexOf(u8, array, "<string>")) |start| if (std.mem.indexOfPos(u8, array, start, "</string>")) |tail| {
                try out.object.put(s.i.r.a, "argument_program", .{ .string = try xmlText(s, array[start + 8 .. tail]) });
            };
            rest = rest[finish + 8 ..];
            key = "";
        }
    }
    return out;
}
fn elapsed(text_: []const u8) i64 {
    var text = text_;
    var days: i64 = 0;
    if (std.mem.indexOfScalar(u8, text, '-')) |at| {
        days = std.fmt.parseInt(i64, text[0..at], 10) catch 0;
        text = text[at + 1 ..];
    }
    var parts = std.mem.splitScalar(u8, text, ':');
    var result: i64 = 0;
    while (parts.next()) |part| {
        const n = std.fmt.parseInt(i64, part, 10) catch return 0;
        result = result *| 60 +| n;
    }
    return days *| 86400 +| result;
}
pub fn run(s: *spring.Scan) ![]V {
    const i = s.i;
    var rows: std.array_list.Managed(V) = .init(i.r.a);
    const uid = try std.fmt.allocPrint(i.r.a, "{d}", .{std.c.getuid()});
    var running = std.StringHashMap([]const u8).init(i.r.a);
    var seen = std.StringHashMap(void).init(i.r.a);
    var apple = std.StringHashMap(void).init(i.r.a);
    var listeners = std.StringHashMap(void).init(i.r.a);
    if (try s.command(&.{ "launchctl", "list" })) |text| {
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |line| {
            const fs = try fields(s, line);
            if (fs.len >= 3 and !std.mem.eql(u8, fs[0], "PID")) try running.put(fs[2], fs[0]);
        }
    }
    if (try s.command(&.{ "lsof", "-nP", "-a", "-u", uid, "-iTCP", "-sTCP:LISTEN", "-Fp" })) |text| {
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |line| if (std.mem.startsWith(u8, line, "p")) {
            try listeners.put(line[1..], {});
        };
    }
    for ([_][]const u8{ try s.path("Library/LaunchAgents"), "/Library/LaunchAgents", "/Library/LaunchDaemons" }) |root| {
        const entries = spring.vcs.directories(i, root) catch |err| {
            if (err != error.FileNotFound) try s.problem(root, "cannot list launch services");
            continue;
        };
        for (entries) |name| {
            if (s.expired()) break;
            if (!std.mem.endsWith(u8, name, ".plist")) continue;
            const path = try i.r.path(&.{ root, name });
            var target = path;
            var link: []const u8 = "";
            const st = std.Io.Dir.cwd().statFile(i.r.io, path, .{ .follow_symlinks = false }) catch {
                try s.problem(path, "cannot stat file");
                continue;
            };
            if (st.kind == .sym_link) {
                var buffer: [4096]u8 = undefined;
                const len = std.Io.Dir.cwd().readLink(i.r.io, path, &buffer) catch 0;
                link = try i.r.a.dupe(u8, buffer[0..len]);
                target = std.Io.Dir.cwd().realPathFileAlloc(i.r.io, path, i.r.a) catch {
                    try s.problem(path, "cannot resolve launch service symlink");
                    try rows.append(try spring.maps.value(i, .{ .kind = "launch_service", .source = path, .symlink_target = link, .flags = &[_][]const u8{"unresolved_link"} }));
                    continue;
                };
            }
            const info = std.Io.Dir.cwd().statFile(i.r.io, target, .{ .follow_symlinks = false }) catch continue;
            if (info.kind != .file) {
                try s.problem(path, "not a regular file; skipped");
                continue;
            }
            if (info.size > 4 * 1024 * 1024) {
                try s.problem(path, "cannot parse launch service");
                continue;
            }
            const text = (i.r.read(target) catch null) orelse {
                try s.problem(path, "cannot read file");
                continue;
            };
            if (text.len == 0) continue;
            var v = try plist(s, text);
            if (v.object.count() == 0) if (try s.command(&.{ "plutil", "-convert", "json", "-o", "-", target })) |converted| {
                v = try plist(s, converted);
            };
            if (v.object.count() == 0) {
                try s.problem(path, "cannot parse launch service");
                continue;
            }
            const label = string(field(v, "Label"));
            try seen.put(label, {});
            if (std.mem.startsWith(u8, label, "com.apple.")) {
                try apple.put(label, {});
                continue;
            }
            var command = string(field(v, "Program"));
            if (command.len == 0) command = string(field(v, "argument_program"));
            if (command.len == 0) {
                const args = field(v, "ProgramArguments");
                if (args == .array and args.array.items.len > 0) command = string(args.array.items[0]);
            }
            const p = try spring.program(s, command);
            const pid = running.get(label) orelse "";
            const loaded = running.contains(label);
            const alive = loaded and !std.mem.eql(u8, pid, "-") and !std.mem.eql(u8, pid, "0");
            var row = try spring.maps.value(i, .{ .kind = "launch_service", .source = path, .label = label, .program = p.path, .program_exists = p.exists, .loaded = loaded, .running = alive, .pid = pid, .last_run = if (alive) @as([]const u8, "currently running") else "unknown", .flags = @as([]const []const u8, &.{}) });
            if (!p.exists) try spring.appendFlag(i, &row, "program_missing");
            if (listeners.contains(pid)) try spring.appendFlag(i, &row, "listening_tcp");
            if (link.len > 0) {
                try spring.maps.put(i, &row, "symlink_target", link);
                try spring.maps.put(i, &row, "resolved_target", target);
            }
            if (std.mem.startsWith(u8, root, "/Library/")) {
                try row.object.put(i.r.a, "loaded", .null);
                try row.object.put(i.r.a, "running", .null);
                try spring.maps.put(i, &row, "last_run", "unknown; launchctl list covers the current bootstrap domain only");
            }
            try spring.maps.put(i, &row, "modified", try @import("session_learning.zig").formatTime(i.r, @intCast(@divFloor(info.mtime.nanoseconds, 1000000000))));
            try rows.append(row);
        }
    }
    var labels: std.array_list.Managed([]const u8) = .init(i.r.a);
    var iterator = running.keyIterator();
    while (iterator.next()) |key| try labels.append(key.*);
    std.mem.sort([]const u8, labels.items, {}, spring.vcs.less);
    for (labels.items) |label| {
        if (std.mem.startsWith(u8, label, "com.apple.")) {
            try apple.put(label, {});
            continue;
        }
        if (seen.contains(label)) continue;
        const pid = running.get(label).?;
        var row = try spring.maps.value(i, .{ .kind = "launchd_job", .label = label, .loaded = true, .running = !std.mem.eql(u8, pid, "-") and !std.mem.eql(u8, pid, "0"), .pid = pid, .source = "launchctl list", .flags = @as([]const []const u8, &.{}) });
        if (listeners.contains(pid)) try spring.appendFlag(i, &row, "listening_tcp");
        try rows.append(row);
    }
    if (try s.command(&.{ "ps", "-U", uid, "-o", "pid=,etime=,comm=" })) |text| {
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |line| {
            const fs = try fields(s, line);
            if (fs.len < 3) continue;
            if (s.expired()) break;
            const p = try spring.program(s, try std.mem.join(i.r.a, " ", fs[2..]));
            if (p.exists and try @import("spring_signatures.zig").system(s, p.path) and !listeners.contains(fs[0])) continue;
            var row = try spring.maps.value(i, .{ .kind = "flagged_user_process", .pid = fs[0], .elapsed_seconds = elapsed(fs[1]), .program = p.path, .program_exists = p.exists, .last_run = "currently running", .flags = @as([]const []const u8, &.{}) });
            if (!p.exists) try spring.appendFlag(i, &row, "program_missing");
            if (listeners.contains(fs[0])) try spring.appendFlag(i, &row, "listening_tcp");
            try rows.append(row);
        }
    }
    if (try s.command(&.{ "brew", "services", "list", "--json" })) |text| {
        const services = i.r.json(V, text) catch .null;
        if (services != .array) try s.problem("brew services", "invalid JSON output") else for (services.array.items) |v| {
            var row = try spring.maps.value(i, .{ .kind = "brew_service", .last_run = "unknown" });
            try row.object.put(i.r.a, "name", field(v, "name"));
            try row.object.put(i.r.a, "status", field(v, "status"));
            try rows.append(row);
        }
    }
    if (try s.command(&.{ "crontab", "-l" })) |text| {
        var lines = std.mem.splitScalar(u8, text, '\n');
        var n: usize = 0;
        while (lines.next()) |line_| {
            n += 1;
            const line = std.mem.trim(u8, line_, " \t\r");
            if (line.len == 0 or line[0] == '#') continue;
            const fs = try fields(s, line);
            const offset: usize = if (line[0] == '@') 1 else 5;
            if (fs.len > offset) try rows.append(try spring.maps.value(i, .{ .kind = "user_crontab", .line = n, .program = fs[offset], .arguments = "omitted", .last_run = "unknown" }));
        }
    }
    if (try s.command(&.{ "sfltool", "dumpbtm" })) |text| {
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |line_| {
            const line = std.mem.trim(u8, line_, " \t\r");
            if (std.mem.startsWith(u8, line, "Name:")) try rows.append(try spring.maps.value(i, .{ .kind = "login_item", .name = std.mem.trim(u8, line[5..], " \t"), .status = "unknown; registration is not running evidence" }));
        }
    }
    try rows.append(try spring.maps.value(i, .{ .kind = "apple_system_jobs_summary", .omitted_count = apple.count() }));
    return @import("spring_signatures.zig").run(s, rows.items);
}
