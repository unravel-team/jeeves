// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Runtime = @import("runtime.zig").Runtime;
const session_extract = @import("session_extract.zig");

const eql = std.mem.eql;

const help =
    \\\\Usage: jeeves plugin run session_learning extract [options]
    \\Extract options:
    \\  --since RFC3339           Inclusive start timestamp
    \\  --until RFC3339           Exclusive end timestamp
    \\  --out PATH                Private output directory (0700)
    \\  --pi-root PATH            Explicit Pi session root
    \\  --claude-root PATH        Explicit Claude session root
    \\  --claude-live PATH        Explicit Claude live-session directory
    \\  --agy-root PATH           Explicit Antigravity (agy) brain directory
    \\  --exclude-cwd PATH        Exclude sessions under this cwd (repeatable)
    \\  --max-message-chars N     Maximum redacted characters per message (default 8000)
    \\
;

fn extract(r: *Runtime, args: []const []const u8, out: *std.Io.Writer) !void {
    var o: session_extract.Options = .{};
    var excluded_ids: std.array_list.Managed([]const u8) = .init(r.a);
    var excluded: std.array_list.Managed([]const u8) = .init(r.a);
    var n: usize = 1;
    while (n < args.len) : (n += 1) {
        const raw = args[n];
        if (!std.mem.startsWith(u8, raw, "-") or raw.len == 1) return r.usage("unexpected extract arguments", .{});
        if (eql(u8, raw, "--")) {
            if (n + 1 != args.len) return r.usage("unexpected extract arguments", .{});
            break;
        }
        const flag = std.mem.trimStart(u8, raw, "-");
        const at = std.mem.indexOfScalar(u8, flag, '=');
        const key = if (at) |p| flag[0..p] else flag;
        if (eql(u8, key, "help") or eql(u8, key, "h")) return out.writeAll(help);
        const value = if (at) |p| flag[p + 1 ..] else blk: {
            n += 1;
            if (n >= args.len or @import("cli.zig").flagShaped(args[n])) return r.usage("flag --{s} requires a value", .{key});
            break :blk args[n];
        };
        if (eql(u8, key, "exclude-cwd")) {
            try excluded.append(value);
        } else if (eql(u8, key, "exclude-session")) {
            try excluded_ids.append(value);
        } else if (eql(u8, key, "max-message-chars")) {
            o.max_message_chars = std.fmt.parseInt(i64, value, 0) catch return r.usage("invalid integer for --max-message-chars: {s}", .{value});
        } else if (eql(u8, key, "since")) {
            o.since = value;
        } else if (eql(u8, key, "until")) {
            o.until = value;
        } else if (eql(u8, key, "out")) {
            o.out = value;
        } else if (eql(u8, key, "pi-root")) {
            o.pi_root = value;
        } else if (eql(u8, key, "claude-root")) {
            o.claude_root = value;
        } else if (eql(u8, key, "claude-live")) {
            o.claude_live = value;
        } else if (eql(u8, key, "agy-root")) {
            o.agy_root = value;
        } else return r.usage("unknown flag --{s}", .{key});
    }
    o.exclude_cwd = excluded.items;
    o.exclude_sessions = excluded_ids.items;
    try std.json.Stringify.value(try session_extract.run(r, o), .{}, out);
    try out.writeByte('\n');
}

fn pluginRun(r: *Runtime, args: []const []const u8, out: *std.Io.Writer) !void {
    if (args.len > 0 and eql(u8, args[0], "extract")) return extract(r, args, out);
    if (args.len == 2 and eql(u8, args[0], "hook") and eql(u8, args[1], "watch.tick")) return @import("learning_hook.zig").run(r, out);
    return r.usage("expected extract or hook watch.tick", .{});
}
pub fn pluginMain(init: std.process.Init) void {
    @import("entry.zig").main(init, "session_learning", pluginRun);
}
