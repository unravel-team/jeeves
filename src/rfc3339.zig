// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Runtime = @import("runtime.zig").Runtime;

pub fn formatTime(r: *Runtime, seconds: i64) ![]const u8 {
    // RFC3339 UTC dates can precede the Unix epoch (configured extraction windows).
    var year: i64 = 1970;
    var days = @divFloor(seconds, 86400);
    while (days < 0) {
        year -= 1;
        days += std.time.epoch.getDaysInYear(@intCast(year));
    }
    while (days >= std.time.epoch.getDaysInYear(@intCast(year))) {
        days -= std.time.epoch.getDaysInYear(@intCast(year));
        year += 1;
    }
    var month: u4 = 1;
    while (days >= std.time.epoch.getDaysInMonth(@intCast(year), @fromBackingInt(month))) {
        days -= std.time.epoch.getDaysInMonth(@intCast(year), @fromBackingInt(month));
        month += 1;
    }
    const time = @mod(seconds, 86400);
    return std.fmt.allocPrint(r.a, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}Z", .{ @as(u64, @intCast(year)), month, @as(u64, @intCast(days + 1)), @as(u64, @intCast(@divFloor(time, 3600))), @as(u64, @intCast(@divFloor(@mod(time, 3600), 60))), @as(u64, @intCast(@mod(time, 60))) });
}

fn number(s: []const u8) !i64 {
    for (s) |c| if (!std.ascii.isDigit(c)) return error.InvalidTimestamp;
    return std.fmt.parseInt(i64, s, 10) catch error.InvalidTimestamp;
}

// RFC3339 with nanosecond fractions and signed offsets; no date library needed.
pub fn timestamp(s: []const u8) !i128 {
    if (s.len < 19) return error.InvalidTimestamp;
    // time.Parse also accepts a one-digit hour and comma fractions.
    const colon: usize = if (s[12] == ':') 12 else 13;
    if (s.len < colon + 7 or s[4] != '-' or s[7] != '-' or s[10] != 'T' or s[colon] != ':' or s[colon + 3] != ':') return error.InvalidTimestamp;
    const year = try number(s[0..4]);
    const month = try number(s[5..7]);
    const day = try number(s[8..10]);
    const hour = try number(s[11..colon]);
    const minute = try number(s[colon + 1 .. colon + 3]);
    const second = try number(s[colon + 4 .. colon + 6]);
    if (month < 1 or month > 12 or day < 1 or hour > 23 or minute > 59 or second > 59) return error.InvalidTimestamp;
    if (day > std.time.epoch.getDaysInMonth(@intCast(year), @fromBackingInt(@intCast(month)))) return error.InvalidTimestamp;
    const y = year - 1;
    var days = 365 * y + @divFloor(y, 4) - @divFloor(y, 100) + @divFloor(y, 400) - 719162;
    var m: u4 = 1;
    while (m < month) : (m += 1) days += std.time.epoch.getDaysInMonth(@intCast(year), @fromBackingInt(@intCast(m)));
    days += day - 1;
    var at: usize = colon + 6;
    var nanos: i128 = 0;
    if (s[at] == '.' or s[at] == ',') {
        at += 1;
        const start = at;
        while (at < s.len and std.ascii.isDigit(s[at])) : (at += 1) {
            if (at - start < 9) nanos = nanos * 10 + (s[at] - '0');
        }
        if (at == start) return error.InvalidTimestamp;
        var digits = @min(at - start, 9);
        while (digits < 9) : (digits += 1) nanos *= 10;
    }
    var offset: i64 = 0;
    const zone = s[at..];
    if (!std.mem.eql(u8, zone, "Z")) {
        if (zone.len != 6 or (zone[0] != '+' and zone[0] != '-') or zone[3] != ':') return error.InvalidTimestamp;
        const h = try number(zone[1..3]);
        const min = try number(zone[4..6]);
        if (h > 24 or min > 60) return error.InvalidTimestamp;
        offset = (h * 60 + min) * 60;
        if (zone[0] == '-') offset = -offset;
    }
    return @as(i128, days * 86400 + hour * 3600 + minute * 60 + second - offset) * 1_000_000_000 + nanos;
}
