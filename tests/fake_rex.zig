// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
//! Minimal stateful Rex protocol fake. It never executes a terminal payload.
const std = @import("std");
const Dir = std.Io.Dir;
const Session = struct { session_id: []const u8, label: []const u8 };
const Window = struct { session_id: []const u8 = "session:1", window_id: []const u8, label: []const u8, layers: []const Layer };
const Layer = struct { blocks: []const Block };
const Block = struct { block_id: []const u8, creator_name: []const u8 = "com.superlogical.terminal", flavor: []const u8 = "com.superlogical.terminal.shell", host_id: []const u8 = "local", host: []const u8 = "", availability: ?struct { state: []const u8 } = null };
const State = struct { sessions: []const Session = &.{}, exists: bool = false, next: usize = 1, windows: []const Window = &.{}, observed_intents: usize = 0 };
fn read(a: std.mem.Allocator, io: std.Io, root: []const u8, suffix: []const u8) !?[]const u8 {
    return Dir.cwd().readFileAlloc(io, try std.fs.path.join(a, &.{ root, suffix }), a, .limited(1024 * 1024)) catch |err| switch (err) {
        error.FileNotFound => null,
        else => return err,
    };
}
fn value(args: []const []const u8, flag: []const u8) ![]const u8 {
    for (args, 0..) |arg, n| if (std.mem.eql(u8, arg, flag) and n + 1 < args.len) return args[n + 1];
    return error.MissingFakeArgument;
}
pub fn run(a: std.mem.Allocator, io: std.Io, root: []const u8, argv: []const []const u8) ![]const u8 {
    const args = if (argv.len > 4 and std.mem.eql(u8, argv[2], "-S")) pinned: {
        if (!std.mem.eql(u8, argv[3], "unix:///synthetic.sock")) return error.InvalidRexProtocol;
        break :pinned try std.mem.concat(a, []const u8, &.{ argv[0..2], argv[4..] });
    } else argv;
    if (args.len == 2 and std.mem.eql(u8, args[1], "--version")) return "rex synthetic\n";
    if (args.len < 3 or (!std.mem.eql(u8, args[1], "--autostart=false") and !std.mem.eql(u8, args[1], "--autostart=true"))) return error.InvalidRexProtocol;
    const command = args[2];
    const mode = (try read(a, io, root, "rex-mode")) orelse "";
    var state: State = if (try read(a, io, root, "output/rex-state.json")) |bytes| (try std.json.parseFromSlice(State, a, bytes, .{ .allocate = .alloc_always })).value else .{};
    const other_session = std.mem.eql(u8, mode, "moved-tab") or std.mem.eql(u8, mode, "other-session-error");
    var out: []const u8 = undefined;
    const api = std.mem.eql(u8, command, "api");
    if (api and (args.len != 6 or !std.mem.eql(u8, args[3], "call"))) return error.InvalidRexProtocol;
    const params = if (api) try std.json.parseFromSliceLeaky(struct { session_id: []const u8 = "", block_id: []const u8 = "", label: []const u8 = "" }, a, args[5], .{}) else null;
    if (api and std.mem.eql(u8, args[4], "session.set_block_label")) {
        for (state.windows) |win| {
            if (std.mem.eql(u8, win.session_id, params.?.session_id) and std.mem.eql(u8, win.label, params.?.label) and std.mem.eql(u8, win.layers[0].blocks[0].block_id, params.?.block_id)) return "{}";
        }
        return error.InvalidBlockLabel;
    }
    if (api and std.mem.eql(u8, args[4], "server.status")) return "{\"host_id\":\"local\"}";
    if (api and std.mem.eql(u8, args[4], "session.list_blocks")) return if (std.mem.eql(u8, mode, "detached")) "{\"blocks\":[{\"block_id\":\"block:2\"}]}" else "{\"blocks\":[]}";
    if (std.mem.eql(u8, command, "whoami")) {
        return std.json.Stringify.valueAlloc(a, .{ .endpoint = if (std.mem.eql(u8, mode, "remote")) "tcp://not-local.invalid:9999" else if (std.mem.eql(u8, mode, "other-server")) "unix:///other-synthetic.sock" else "unix:///synthetic.sock" }, .{});
    } else if (std.mem.eql(u8, command, "ls")) {
        const sessions: []const Session = if (std.mem.eql(u8, mode, "duplicate-sessions")) &.{ .{ .session_id = "session:1", .label = "Jeeves" }, .{ .session_id = "session:2", .label = "Jeeves" } } else if (other_session) &.{ .{ .session_id = "session:1", .label = "Jeeves" }, .{ .session_id = "session:2", .label = "Other work" } } else if (state.sessions.len != 0) state.sessions else if (state.exists) &.{.{ .session_id = "session:1", .label = "Jeeves" }} else &.{};
        return std.json.Stringify.valueAlloc(a, .{ .sessions = sessions }, .{});
    } else if (api and std.mem.eql(u8, args[4], "session.view")) {
        const sid = params.?.session_id;
        const moved = std.mem.eql(u8, sid, "session:2");
        if (moved and std.mem.eql(u8, mode, "other-session-error")) try fail(io, "synthetic failure inspecting the second session\n");
        if (try read(a, io, root, "snapshot.json")) |raw| return raw;
        var windows: std.array_list.Managed(Window) = .init(a);
        for (state.windows) |w| {
            if (if (other_session) moved else std.mem.eql(u8, w.session_id, sid)) try windows.append(w);
        }
        if (windows.items.len == 0) return std.json.Stringify.valueAlloc(a, .{ .revision = 35, .session_id = sid, .label = "Jeeves" }, .{});
        return std.json.Stringify.valueAlloc(a, .{ .revision = 35, .session_id = sid, .label = if (moved) "Other work" else "Jeeves", .windows = windows.items }, .{});
    } else if (api and (std.mem.eql(u8, args[4], "com.superlogical.terminal.process") or std.mem.eql(u8, args[4], "com.superlogical.terminal.title"))) {
        if (params.?.session_id.len == 0 or params.?.block_id.len == 0) return error.InvalidRexProtocol;
        if (std.mem.eql(u8, args[4], "com.superlogical.terminal.title")) return "{\"title\":\"Shell\"}";
        if (std.mem.eql(u8, mode, "no-foreground")) return "{\"foreground\":null}";
        const pid = if (try read(a, io, root, "rex-foreground-pid")) |text| try std.fmt.parseInt(std.c.pid_t, std.mem.trim(u8, text, " \n"), 10) else std.c.getppid();
        const live_pi = if (std.posix.kill(pid, @fromBackingInt(0))) |_| true else |_| false;
        const program = if (std.mem.eql(u8, mode, "pi")) (if (live_pi) "pi" else "sh") else if (std.mem.eql(u8, mode, "idle-shell") or std.mem.eql(u8, mode, "split-on-close") or std.mem.eql(u8, params.?.block_id, "block:extra")) "sh" else if (std.mem.eql(u8, mode, "other-work")) "make" else if (std.mem.eql(u8, mode, "agy")) "agy" else "claude";
        return std.json.Stringify.valueAlloc(a, .{ .foreground = .{ .pid = pid, .argv0 = program, .cwd = try std.fs.path.join(a, &.{ root, "home" }) } }, .{});
    } else if (std.mem.eql(u8, command, "new") or (std.mem.eql(u8, command, "window") and args.len > 3 and std.mem.eql(u8, args[3], "new"))) {
        if (std.mem.eql(u8, mode, "fail-before-create")) try fail(io, "synthetic failure before terminal creation\n");
        const is_group = std.mem.eql(u8, command, "new");
        const sid = if (is_group) blk: {
            const sid = try std.fmt.allocPrint(a, "session:{d}", .{state.sessions.len + 1});
            state.sessions = try std.mem.concat(a, Session, &.{ state.sessions, &.{.{ .session_id = sid, .label = args[3] }} });
            break :blk sid;
        } else args[5];
        state.exists = true;
        const label = if (is_group) value(args, "--window") catch "" else args[6];
        const wid = try std.fmt.allocPrint(a, "window:{d}", .{state.next});
        const bid = try std.fmt.allocPrint(a, "block:{d}", .{state.next});
        if (label.len > 0) {
            if (std.mem.eql(u8, label, "Jeeves agent") or std.mem.startsWith(u8, label, "Jeeves deputy: ") or std.mem.eql(u8, label, "Jeeves watchdog")) {
                const receipt = if (std.mem.eql(u8, label, "Jeeves agent")) "state/manager.json" else if (std.mem.eql(u8, label, "Jeeves watchdog")) "state/watchdog.json" else try std.fmt.allocPrint(a, "state/deputies/{s}/manager.json", .{label["Jeeves deputy: ".len..]});
                const bytes = (try read(a, io, root, receipt)) orelse return error.LaunchWithoutIntent;
                const v = (try std.json.parseFromSlice(std.json.Value, a, bytes, .{})).value;
                if (!std.mem.eql(u8, v.object.get("phase").?.string, "launching")) return error.LaunchWithoutIntent;
                state.observed_intents += 1;
            }
            const windows = try a.alloc(Window, state.windows.len + 1);
            @memcpy(windows[0..state.windows.len], state.windows);
            const blocks = try a.alloc(Block, 1);
            blocks[0] = .{ .block_id = bid };
            const layers = try a.alloc(Layer, 1);
            layers[0] = .{ .blocks = blocks };
            windows[state.windows.len] = .{ .session_id = sid, .window_id = wid, .label = label, .layers = layers };
            state.windows = windows;
            state.next += 1;
        }
        out = if (is_group) try std.json.Stringify.valueAlloc(a, .{ .session_id = sid, .initial_windows = .{.{ .block_ids = .{bid} }} }, .{}) else try std.json.Stringify.valueAlloc(a, .{ .window_id = wid, .block_ids = .{bid} }, .{});
    } else if (api and std.mem.eql(u8, args[4], "block.close")) {
        if (std.mem.eql(u8, mode, "close-error")) try fail(io, "synthetic tab close failure\n");
        var windows: std.array_list.Managed(Window) = .init(a);
        for (state.windows) |w| {
            if (std.mem.eql(u8, w.session_id, params.?.session_id) and w.layers.len == 1 and w.layers[0].blocks.len == 1 and std.mem.eql(u8, w.layers[0].blocks[0].block_id, params.?.block_id)) {
                if (std.mem.eql(u8, mode, "split-on-close")) try windows.append(.{ .window_id = w.window_id, .session_id = w.session_id, .label = w.label, .layers = &.{.{ .blocks = &.{.{ .block_id = "neighbor" }} }} });
                continue;
            }
            try windows.append(w);
        }
        state.windows = windows.items;
        out = "{}";
    } else return error.UnsupportedRexOperation;
    try Dir.cwd().writeFile(io, .{ .sub_path = try std.fs.path.join(a, &.{ root, "output/rex-state.json" }), .data = try std.json.Stringify.valueAlloc(a, state, .{}), .flags = .{ .permissions = .fromMode(0o600) } });
    if (std.mem.eql(u8, mode, "fail-after-create")) try fail(io, "synthetic failure after terminal creation\n");
    return out;
}
fn fail(io: std.Io, message: []const u8) !noreturn {
    try std.Io.File.stderr().writeStreamingAll(io, message);
    std.process.exit(9);
}
