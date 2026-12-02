// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Runtime = @import("runtime.zig").Runtime;
const instance = @import("instance.zig");
const spring_clean = @import("spring_clean.zig");
const version = @import("build_options").version;

const eql = std.mem.eql;

const help =
    \\Usage: jeeves-spring-clean [--home PATH] [options]
    \\
    \\Read-only cleanup and exposure audit JSON (processes, MCP servers, skills,
    \\credentials, and caches). Never deletes files, kills processes, or rotates secrets.
    \\
    \\Options:
    \\  --help, -h                 Show this help without loading a home.
    \\  --version                  Print the local build version.
    \\  --home PATH                Select the Jeeves home.
    \\  --section NAME             Run one section: processes, mcp_servers, skills, credentials, other.
    \\  --since DURATION           Usage window (default 2160h).
    \\  --credential-budget DUR    Shared transcript scan time budget (default 10m).
    \\
;

fn run(r: *Runtime, argv: []const []const u8, out: *std.Io.Writer) !void {
    if (argv.len == 1 and (eql(u8, argv[0], "version") or eql(u8, argv[0], "--version"))) return out.writeAll("jeeves-spring-clean " ++ version ++ "\n");
    var home: ?[]const u8 = null;
    var o: spring_clean.Options = .{};
    var n: usize = 0;
    while (n < argv.len) : (n += 1) {
        const raw = argv[n];
        if (eql(u8, raw, "--")) {
            if (n + 1 != argv.len) return r.usage("unexpected arguments; use --help", .{});
            break;
        }
        if (raw.len < 2 or raw[0] != '-') return r.usage("unexpected arguments; use --help", .{});
        const flag = if (std.mem.startsWith(u8, raw, "--")) raw[2..] else raw[1..];
        const eq = std.mem.indexOfScalar(u8, flag, '=');
        const key = if (eq) |at| flag[0..at] else flag;
        var val: ?[]const u8 = if (eq) |at| flag[at + 1 ..] else null;
        if (eql(u8, key, "help") or eql(u8, key, "h")) return out.writeAll(help);
        if (eql(u8, key, "home") or eql(u8, key, "section") or eql(u8, key, "since") or eql(u8, key, "credential-budget")) {
            if (val == null) {
                n += 1;
                if (n >= argv.len or @import("cli.zig").flagShaped(argv[n])) return r.usage("flag --{s} requires a value", .{key});
                val = argv[n];
            }
            if (eql(u8, key, "home")) {
                home = val.?;
            } else if (eql(u8, key, "section")) {
                o.section = val.?;
            } else {
                const seconds = spring_clean.duration(val.?) catch return r.usage("invalid duration for --{s}: {s}", .{ key, val.? });
                if (eql(u8, key, "since")) o.since = seconds else o.credential_budget = seconds;
            }
        } else return r.usage("unknown flag --{s}", .{key});
    }
    try spring_clean.validate(r, o);
    const i = try instance.resolve(r, home);
    try std.json.Stringify.value(try spring_clean.run(i, o), .{}, out);
    try out.writeByte('\n');
}

fn inventory(r: *Runtime, argv: []const []const u8, out: *std.Io.Writer) !void {
    if (argv.len == 0 or !eql(u8, argv[0], "inventory")) return r.usage("expected inventory", .{});
    for (argv[1..]) |arg| if (eql(u8, arg, "--home") or eql(u8, arg, "-home") or std.mem.startsWith(u8, arg, "--home=") or std.mem.startsWith(u8, arg, "-home=")) return r.usage("select --home before plugin run", .{});
    return run(r, argv[1..], out);
}
pub fn pluginMain(init: std.process.Init) void {
    @import("entry.zig").main(init, "spring_cleaning inventory", inventory);
}

pub fn main(init: std.process.Init) void {
    @import("entry.zig").main(init, "jeeves-spring-clean", run);
}
