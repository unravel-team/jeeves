// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");

pub const Mode = enum { auto, always, never };
pub const Style = enum { plain, bold, dim, cyan, green, yellow, red, status };

pub fn statusStyle(value: []const u8) Style {
    for ([_][]const u8{ "current", "current and wired", "running", "active", "ok", "clean", "reloaded", "restarted", "landed", "launched" }) |word|
        if (std.mem.eql(u8, value, word)) return .green;
    for ([_][]const u8{ "error", "conflict", "offline", "owner-gone", "pane-gone", "failed" }) |word|
        if (std.mem.eql(u8, value, word)) return .red;
    for ([_][]const u8{ "warn", "warning", "needs-update", "needs-you", "missing", "outdated", "modified", "not configured", "unknown", "unconfirmed", "unattached", "dangling", "forgotten", "dirty", "unlanded", "launching", "resuming" }) |word|
        if (std.mem.eql(u8, value, word)) return .yellow;
    if (std.mem.startsWith(u8, value, "needs ")) return .yellow;
    return .dim;
}

pub const Palette = struct {
    enabled: bool = false,

    pub fn forFile(mode: Mode, io: std.Io, env: *const std.process.Environ.Map, file: std.Io.File) Palette {
        return .{ .enabled = switch (mode) {
            .always => true,
            .never => false,
            .auto => std.mem.eql(u8, env.get("NO_COLOR") orelse "", "") and !std.mem.eql(u8, env.get("TERM") orelse "", "dumb") and (file.isTty(io) catch false),
        } };
    }

    fn start(style: Style) []const u8 {
        return switch (style) {
            .plain => "",
            .bold => "\x1b[1m",
            .dim => "\x1b[2m",
            .cyan => "\x1b[36m",
            .green => "\x1b[32m",
            .yellow => "\x1b[33m",
            .red => "\x1b[31m",
            .status => unreachable,
        };
    }

    pub fn paint(p: Palette, style: Style, value: []const u8) Painted {
        if (!p.enabled) return .{ .prefix = "", .value = value };
        const resolved = if (style == .status) statusStyle(value) else style;
        return .{ .prefix = start(resolved), .value = value };
    }

    pub fn write(p: Palette, out: *std.Io.Writer, style: Style, value: []const u8) !void {
        try p.paint(style, value).format(out);
    }
};

const Painted = struct {
    prefix: []const u8,
    value: []const u8,

    pub fn format(self: Painted, out: *std.Io.Writer) std.Io.Writer.Error!void {
        if (self.value.len == 0) return;
        try out.writeAll(self.prefix);
        try out.writeAll(self.value);
        if (self.prefix.len > 0) try out.writeAll("\x1b[0m");
    }
};
