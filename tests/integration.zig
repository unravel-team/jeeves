// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
//! Executable contracts. No production module imports and no live tools.
const std = @import("std");
const A = std.mem.Allocator;
const Dir = std.Io.Dir;
const Value = std.json.Value;
const tools = [_][]const u8{ "br", "rex", "herdr", "pi", "claude", "agy", "jj", "git", "gh", "node", "ssh", "ps", "lsof", "dscl", "launchctl", "open" };

const Harness = struct {
    a: A,
    io: std.Io,
    root: []const u8,
    binary: []const u8,
    spring_binary: []const u8,
    learning_binary: []const u8,
    helper: []const u8,
    env: std.process.Environ.Map,
    transcript: std.array_list.Managed([]const u8),
    count: usize = 0,
    run_ids: std.array_list.Managed([]const u8),
    session_ids: std.array_list.Managed([]const u8),
    learning_title: ?[]const u8 = null,

    fn path(h: *Harness, suffix: []const u8) ![]const u8 {
        return std.fs.path.join(h.a, &.{ h.root, suffix });
    }
    fn write(h: *Harness, suffix: []const u8, bytes: []const u8) !void {
        const p = try h.path(suffix);
        if (std.fs.path.dirname(p)) |parent| try Dir.cwd().createDirPath(h.io, parent);
        try Dir.cwd().writeFile(h.io, .{ .sub_path = p, .data = bytes, .flags = .{ .permissions = .fromMode(0o600) } });
    }
    fn read(h: *Harness, suffix: []const u8) ![]const u8 {
        return Dir.cwd().readFileAlloc(h.io, try h.path(suffix), h.a, .limited(16 * 1024 * 1024));
    }
    fn init(a: A, io: std.Io, root: []const u8, binary: []const u8, spring_binary: []const u8, learning_binary: []const u8, helper: []const u8) !Harness {
        var h: Harness = .{ .a = a, .io = io, .root = root, .binary = binary, .spring_binary = spring_binary, .learning_binary = learning_binary, .helper = helper, .env = .init(a), .transcript = .init(a), .run_ids = .init(a), .session_ids = .init(a) };
        for ([_][]const u8{ "home/config", "state", "logs", "tools", "calls", "repositories", "output" }) |p| try Dir.cwd().createDirPath(io, try h.path(p));
        var private_root = try Dir.cwd().openDir(io, root, .{});
        defer private_root.close(io);
        try private_root.setPermissions(io, .fromMode(0o700));
        for (tools) |tool| try Dir.cwd().symLink(io, helper, try h.path(try std.fmt.allocPrint(a, "tools/{s}", .{tool})), .{});
        try h.env.put("PATH", try h.path("tools"));
        try h.env.put("HOME", root);
        try h.env.put("TMPDIR", root);
        try h.env.put("JEEVES_HOME", try h.path("home"));
        try h.env.put("FIXTURE_ROOT", root);
        try h.env.put("USER", "synthetic");
        try h.env.put("SHELL", "/bin/sh");
        try h.env.put("LANG", "en_US.UTF-8");
        try h.env.put("TZ", "UTC");
        try h.env.put("PI_SESSION_ID", "must-not-leak");
        try h.env.put("PI_INTERCOM_TEST", "must-not-leak");
        try h.env.put("CLAUDECODE", "must-not-leak");
        try h.env.put("ANTIGRAVITY_CONVERSATION_ID", "must-not-leak");
        try h.env.put("ANTIGRAVITY_LS_ADDRESS", "must-not-leak");
        try h.env.put("ANTIGRAVITY_CSRF_TOKEN", "must-not-leak");
        try h.config("rex");
        try h.write("br-response", "[]\n");
        try h.write("rex-response", "{\"sessions\":[]}\n");
        return h;
    }
    fn config(h: *Harness, backend: []const u8) !void {
        const config_ = .{ .state_dir = try h.path("state"), .log_dir = try h.path("logs"), .repositories = .{ .root = try h.path("repositories") }, .terminal = .{ .backend = backend }, .operator = .{ .name = "Synthetic Operator" }, .identity = .{ .session_id = "synthetic-manager" }, .intercom = .{ .package_dir = try h.path("missing-package") } };
        try h.write("home/config/jeeves.json", try std.json.Stringify.valueAlloc(h.a, config_, .{}));
    }
    fn run(h: *Harness, args: []const []const u8, input: []const u8, code: u8) !std.process.RunResult {
        const result = try h.invoke(args, input);
        const actual: u8 = switch (result.term) {
            .exited => |c| c,
            else => 255,
        };
        if (actual != code) {
            std.debug.print("{s}: expected exit {d}, got {d}\nstdout: {s}\nstderr: {s}\n", .{ args[0], code, actual, result.stdout, result.stderr });
            return error.ExitContract;
        }
        return result;
    }
    fn invoke(h: *Harness, args: []const []const u8, input: []const u8) !std.process.RunResult {
        h.count += 1;
        try h.write("capture/stdin", input);
        const stdin = try Dir.cwd().openFile(h.io, try h.path("capture/stdin"), .{});
        defer stdin.close(h.io);
        const stdout = try Dir.cwd().createFile(h.io, try h.path("capture/stdout"), .{ .permissions = .fromMode(0o600) });
        defer stdout.close(h.io);
        const stderr = try Dir.cwd().createFile(h.io, try h.path("capture/stderr"), .{ .permissions = .fromMode(0o600) });
        defer stderr.close(h.io);
        var argv: std.array_list.Managed([]const u8) = .init(h.a);
        if (args.len > 0 and std.mem.eql(u8, args[0], "spring-clean")) {
            try argv.append(h.spring_binary);
            try argv.appendSlice(args[1..]);
        } else if (args.len > 0 and std.mem.eql(u8, args[0], "session-learning")) {
            try argv.append(h.learning_binary);
            try argv.appendSlice(args[1..]);
        } else {
            try argv.append(h.binary);
            try argv.appendSlice(args);
        }
        var child = try std.process.spawn(h.io, .{ .argv = argv.items, .environ_map = &h.env, .cwd = .{ .path = try h.path("home") }, .stdin = .{ .file = stdin }, .stdout = .{ .file = stdout }, .stderr = .{ .file = stderr }, .pgid = 0 });
        const pid = child.id.?;
        var reaped = false;
        defer {
            // Kill the private process group even on a failed assertion/timeout.
            std.posix.kill(-pid, .KILL) catch {};
            if (!reaped) {
                if (child.id != null) child.kill(h.io) else {
                    var status: c_int = undefined;
                    while (std.posix.errno(std.posix.system.waitpid(pid, &status, 0)) == .INTR) {}
                }
            }
        }
        const Race = union(enum) { done: anyerror!std.process.Child.Term, timeout: std.Io.Cancelable!void };
        var buffer: [2]Race = undefined;
        var select = std.Io.Select(Race).init(h.io, &buffer);
        defer select.cancelDiscard();
        try select.concurrent(.timeout, std.Io.sleep, .{ h.io, std.Io.Duration.fromSeconds(12), .awake });
        select.async(.done, std.process.Child.wait, .{ &child, h.io });
        const term = switch (try select.await()) {
            .done => |r| try r,
            .timeout => return error.ScenarioDeadline,
        };
        reaped = true;
        var status: c_int = undefined;
        if (std.posix.errno(std.posix.system.waitpid(pid, &status, 1)) != .CHILD) return error.UnreapedDirectChild;
        const result: std.process.RunResult = .{ .term = term, .stdout = @constCast(try h.read("capture/stdout")), .stderr = @constCast(try h.read("capture/stderr")) };
        try h.write(try std.fmt.allocPrint(h.a, "capture/{d}.json", .{h.count}), try std.json.Stringify.valueAlloc(h.a, .{ .args = args, .exit = term, .stdout = result.stdout, .stderr = result.stderr }, .{}));
        var comparison_stdout = result.stdout;
        if (std.mem.eql(u8, args[0], "skill") and args.len == 3 and std.mem.eql(u8, args[1], "show") and std.mem.eql(u8, args[2], "instance-guide")) {
            // Only the implementation name differs by design; retain every other guide byte.
            for ([_][]const u8{ "Zig", "Go" }) |language| comparison_stdout = try std.mem.replaceOwned(u8, h.a, comparison_stdout, try std.fmt.allocPrint(h.a, "The binary contains the neutral worker prompt and the {s} extractor.", .{language}), "The binary contains the neutral worker prompt and the <IMPLEMENTATION> extractor.");
        }
        try h.transcript.append(try h.normalize(try std.json.Stringify.valueAlloc(h.a, .{ .args = args, .exit = term, .stdout = try h.normalize(comparison_stdout), .stderr = try h.normalize(result.stderr) }, .{})));
        try h.assertFakeChildrenGone();
        return result;
    }
    fn assertFakeChildrenGone(h: *Harness) !void {
        var dir = try Dir.cwd().openDir(h.io, try h.path("calls"), .{ .iterate = true });
        defer dir.close(h.io);
        var it = dir.iterate();
        while (try it.next(h.io)) |entry| {
            const pid = try std.fmt.parseInt(std.posix.pid_t, std.fs.path.stem(entry.name), 10);
            std.posix.kill(pid, @fromBackingInt(@intCast(0))) catch |err| switch (err) {
                error.ProcessNotFound => continue,
                else => return err,
            };
            return error.LeakedFakeChild;
        }
    }
    fn normalize(h: *Harness, bytes: []const u8) ![]const u8 {
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(try h.path("output/new-home"), &digest, .{});
        const hex = std.fmt.bytesToHex(digest, .lower);
        const id = try std.fmt.allocPrint(h.a, "jeeves-{s}", .{hex[0..16]});
        const ids = try std.mem.replaceOwned(u8, h.a, bytes, id, "jeeves-<HOME_PATH_HASH>");
        const subject_paths = try std.mem.replaceOwned(u8, h.a, ids, h.binary, "<BINARY>");
        var paths = try std.mem.replaceOwned(u8, h.a, subject_paths, h.root, "<ROOT>");
        for (h.run_ids.items, 0..) |id_, index| paths = try std.mem.replaceOwned(u8, h.a, paths, id_, try std.fmt.allocPrint(h.a, "<WATCHDOG_RUN_{d}>", .{index}));
        for (h.session_ids.items, 0..) |id_, index| paths = try std.mem.replaceOwned(u8, h.a, paths, id_, try std.fmt.allocPrint(h.a, "<AGENT_SESSION_{d}>", .{index}));
        if (h.learning_title) |title| paths = try std.mem.replaceOwned(u8, h.a, paths, title, "session-learning <RUN_DATE>");
        var out: std.Io.Writer.Allocating = .init(h.a);
        var n: usize = 0;
        while (n < paths.len) {
            // RFC3339 wall times are volatile. Keep every surrounding byte.
            if (n + 20 <= paths.len and std.ascii.isDigit(paths[n]) and paths[n + 4] == '-' and paths[n + 7] == '-' and paths[n + 10] == 'T' and paths[n + 13] == ':' and paths[n + 16] == ':') {
                var end = n + 19;
                while (end < paths.len and (std.ascii.isDigit(paths[end]) or paths[end] == '.' or paths[end] == '+' or paths[end] == '-' or paths[end] == ':')) : (end += 1) {}
                if (end < paths.len and paths[end] == 'Z') end += 1;
                try out.writer.writeAll("<TIME>");
                n = end;
                continue;
            }
            var matched = false;
            for ([_][]const u8{ "\"pid\":", "\\\"pid\\\":", "\"checked_at\":", "\"started_at\":", "\"quiet_since\":" }) |key| {
                if (!std.mem.startsWith(u8, paths[n..], key)) continue;
                try out.writer.writeAll(key);
                n += key.len;
                while (n < paths.len and paths[n] == ' ') : (n += 1) try out.writer.writeByte(' ');
                if (n < paths.len and std.ascii.isDigit(paths[n])) {
                    while (n < paths.len and (std.ascii.isDigit(paths[n]) or (paths[n] == '.' and key[0] != '\\'))) : (n += 1) {}
                    try out.writer.writeByte('0');
                }
                matched = true;
                break;
            }
            if (matched) continue;
            try out.writer.writeByte(paths[n]);
            n += 1;
        }
        return out.written();
    }
    fn effects(h: *Harness) ![]const u8 {
        var rows: std.array_list.Managed([]const u8) = .init(h.a);
        for ([_][]const u8{ "home", "state", "logs", "output" }) |sub| {
            var dir = try Dir.cwd().openDir(h.io, try h.path(sub), .{ .iterate = true });
            defer dir.close(h.io);
            var walker = try dir.walk(h.a);
            defer walker.deinit();
            while (try walker.next(h.io)) |e| {
                const name = try std.fmt.allocPrint(h.a, "{s}/{s}", .{ sub, e.path });
                const stat = try e.dir.statFile(h.io, e.basename, .{ .follow_symlinks = false });
                var link: [4096]u8 = undefined;
                var bytes = if (e.kind == .file) try dir.readFileAlloc(h.io, e.path, h.a, .limited(16 * 1024 * 1024)) else if (e.kind == .sym_link) link[0..try e.dir.readLink(h.io, e.basename, &link)] else "";
                if (std.mem.eql(u8, name, "state/session-learning/activity.json")) {
                    // The activity hash includes fixture paths and filesystem metadata.
                    // Keep its schema and all other fingerprints intact.
                    const activity = try json(h.a, bytes);
                    const hash = activity.object.get("fingerprint").?.string;
                    if (hash.len != 64) return error.ActivityFingerprintFormat;
                    for (hash) |c| if (!std.ascii.isDigit(c) and !(c >= 'a' and c <= 'f')) return error.ActivityFingerprintFormat;
                    bytes = try std.mem.replaceOwned(u8, h.a, bytes, hash, "<ACTIVITY_FINGERPRINT>");
                }
                try rows.append(try std.json.Stringify.valueAlloc(h.a, .{ .path = try h.normalize(name), .kind = @tagName(e.kind), .mode = stat.permissions.toMode(), .bytes = try h.normalize(bytes) }, .{}));
            }
        }
        std.mem.sort([]const u8, rows.items, {}, less);
        return std.mem.join(h.a, "\n", rows.items);
    }
    fn evidence(h: *Harness) ![]const u8 {
        var calls: std.array_list.Managed([]const u8) = .init(h.a);
        var dir = try Dir.cwd().openDir(h.io, try h.path("calls"), .{ .iterate = true });
        defer dir.close(h.io);
        var it = dir.iterate();
        while (try it.next(h.io)) |e| {
            var call = try json(h.a, try dir.readFileAlloc(h.io, e.name, h.a, .limited(1024 * 1024)));
            const tool = call.object.get("tool").?.string;
            const argv = call.object.getPtr("args").?.array.items;
            // Read-only probe counts are implementation details, not effects.
            // Keep their raw logs, but compare every mutating protocol request.
            const mutating = if (std.mem.eql(u8, tool, "rex")) argv.len > 1 and (std.mem.eql(u8, argv[1].string, "new") or (std.mem.eql(u8, argv[1].string, "window") and argv.len > 2 and (std.mem.eql(u8, argv[2].string, "new") or std.mem.eql(u8, argv[2].string, "close")))) else if (std.mem.eql(u8, tool, "br")) argv.len > 0 and (std.mem.eql(u8, argv[0].string, "create") or std.mem.eql(u8, argv[0].string, "update") or std.mem.eql(u8, argv[0].string, "comments")) else std.mem.eql(u8, tool, "ssh") or std.mem.eql(u8, tool, "node");
            if (!mutating) continue;
            for (argv) |*arg| arg.string = try h.normalize(arg.string);
            try calls.append(try std.json.Stringify.valueAlloc(h.a, call, .{}));
        }
        std.mem.sort([]const u8, calls.items, {}, less);
        return std.fmt.allocPrint(h.a, "{s}\nFILES\n{s}\nMUTATIONS (sorted, duplicates retained)\n{s}\n", .{ try h.normalize(try std.mem.join(h.a, "\n", h.transcript.items)), try h.effects(), try std.mem.join(h.a, "\n", calls.items) });
    }
};
fn less(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}
fn contains(bytes: []const u8, expected: []const u8) !void {
    if (std.mem.indexOf(u8, bytes, expected) == null) {
        std.debug.print("missing {s} in {s}\n", .{ expected, bytes });
        return error.OutputContract;
    }
}
fn equal(expected: []const u8, actual: []const u8) !void {
    if (!std.mem.eql(u8, expected, actual)) {
        std.debug.print("expected {s}, got {s}\n", .{ expected, actual });
        return error.OutputContract;
    }
}
fn json(a: A, bytes: []const u8) !Value {
    return (try std.json.parseFromSlice(Value, a, bytes, .{ .allocate = .alloc_always })).value;
}

fn fake(init: std.process.Init, args: []const []const u8, name: []const u8) !void {
    const a = init.arena.allocator();
    const io = init.io;
    const root = init.environ_map.get("FIXTURE_ROOT") orelse return error.NotAFixture;
    if (init.environ_map.get("PI_SESSION_ID") != null or init.environ_map.get("PI_INTERCOM_TEST") != null or init.environ_map.get("CLAUDECODE") != null or init.environ_map.get("ANTIGRAVITY_CONVERSATION_ID") != null or init.environ_map.get("ANTIGRAVITY_LS_ADDRESS") != null or init.environ_map.get("ANTIGRAVITY_CSRF_TOKEN") != null) return error.AgentIdentityLeaked;
    const pid = std.c.getpid();
    const call = try std.fs.path.join(a, &.{ root, try std.fmt.allocPrint(a, "calls/{d}.json", .{pid}) });
    try Dir.cwd().writeFile(io, .{ .sub_path = call, .data = try std.json.Stringify.valueAlloc(a, .{ .tool = name, .args = args[1..] }, .{}) });
    var output: []const u8 = "";
    if (std.mem.eql(u8, name, "br")) {
        output = try @import("fake_br.zig").run(a, io, root, args);
    } else if (std.mem.eql(u8, name, "rex")) {
        output = try @import("fake_rex.zig").run(a, io, root, args);
    } else if (std.mem.eql(u8, name, "herdr")) {
        output = try @import("fake_herdr.zig").run(a, io, root, args);
    } else if (std.mem.eql(u8, name, "node")) {
        if (args.len > 1 and std.mem.eql(u8, args[1], "--import")) {
            const context = init.environ_map.get("JEEVES_BRIDGE_CONTEXT") orelse return error.MissingBridgeContext;
            try Dir.cwd().writeFile(io, .{ .sub_path = try std.fs.path.join(a, &.{ root, "output/node-context.json" }), .data = context, .flags = .{ .permissions = .fromMode(0o600) } });
            var input_buffer: [4096]u8 = undefined;
            var input_reader = std.Io.File.Reader.init(.stdin(), io, &input_buffer);
            const input = try input_reader.interface.allocRemaining(a, .limited(1024 * 1024));
            try Dir.cwd().writeFile(io, .{ .sub_path = try std.fs.path.join(a, &.{ root, "output/node-stdin.txt" }), .data = input, .flags = .{ .permissions = .fromMode(0o600) } });
            output = "synthetic bridge output\n";
        } else output = "v22.0.0\n";
    } else if (std.mem.eql(u8, name, "jj")) {
        for (args) |arg| if (std.mem.eql(u8, arg, "@ & empty() ~ merges()")) {
            output = "synthetic-clean-commit\n";
        };
    } else if (std.mem.eql(u8, name, "dscl")) {
        std.process.exit(1);
    } else if (std.mem.eql(u8, name, "pi") or std.mem.eql(u8, name, "claude") or std.mem.eql(u8, name, "agy")) {
        output = "synthetic 1.0\n";
    } else if (std.mem.eql(u8, name, "ssh")) {
        try std.Io.File.stderr().writeStreamingAll(io, "synthetic transport failure\n");
        std.process.exit(23);
    }
    try std.Io.File.stdout().writeStreamingAll(io, output);
}

const Scenario = struct { name: []const u8, run: *const fn (*Harness) anyerror!void };
fn basic(h: *Harness) !void {
    const help = try h.run(&.{"--help"}, "", 0);
    try contains(help.stdout, "Usage: jeeves");
    try contains(help.stdout, "--track | --drive | --drop --title TEXT --brief TEXT|-");
    try equal("", help.stderr);
    const invalid = try h.run(&.{"--unknown"}, "", 2);
    try equal("", invalid.stdout);
    try contains(invalid.stderr, "unexpected arguments");
}
fn tasks(h: *Harness) !void {
    const r = try h.run(&.{ "tasks", "--json" }, "", 0);
    const v = try json(h.a, r.stdout);
    for ([_][]const u8{ "ready", "active", "inbox", "revisit" }) |key| if (v.object.get(key).?.array.items.len != 0) return error.TaskContract;
    try equal("", r.stderr);
    try contains((try h.run(&.{"tasks"}, "", 0)).stdout, "(none)");
}
fn events(h: *Harness) !void {
    try h.write("state/events.jsonl", "{\"event\":\"one\"}\n{\"event\":");
    try h.write("state/intercom/inbox.jsonl", "{\"event\":\"message\"}\n");
    try equal("{\"event\":\"one\"}\n{\"event\":\"message\"}\n", (try h.run(&.{"events"}, "", 0)).stdout);
    try equal("", (try h.run(&.{"events"}, "", 0)).stdout);
    try h.write("state/events.jsonl", "{}\n");
    try equal("{}\n", (try h.run(&.{"events"}, "", 0)).stdout);
    const stat = try Dir.cwd().statFile(h.io, try h.path("state/events-cursor.json"), .{});
    if (stat.permissions.toMode() & 0o777 != 0o600) return error.PrivateCursor;
}
fn reports(h: *Harness) !void {
    try h.write("home/projects/INDEX.md", "# Projects\n\n| Project | Unread | What's new |\n|---|---|---|\n");
    try equal("Nothing unread.\n", (try h.run(&.{"unread"}, "", 0)).stdout);
    _ = try h.run(&.{ "note", "alpha", "--title", "Alpha", "--whats-new", "Choose" }, "NEEDS YOU: choose the small option.\nKeep this detail.\n", 0);
    _ = try h.run(&.{ "note", "alpha", "--decision" }, "- **2001-01-01** Use the small option.\n", 0);
    try contains(try h.read("home/projects/alpha/progress.md"), "NEEDS YOU: choose the small option.");
    try contains(try h.read("home/projects/alpha/decisions.md"), "Use the small option.");
    try contains((try h.run(&.{"projects"}, "", 0)).stdout, "alpha");
    const unread = try h.run(&.{ "unread", "alpha", "--decisions", "--needs-you" }, "", 0);
    try contains(unread.stdout, "choose the small option.");
    if (std.mem.indexOf(u8, unread.stdout, "Use the small option.") != null) return error.NeedsYouFilter;
    const before = try h.effects();
    _ = try h.run(&.{ "note", "../escape" }, "must not write", 2);
    try equal(before, try h.effects());
}
fn skills(h: *Harness) !void {
    for ([_][]const u8{ "tell-jeeves", "housekeeping", "local-changes", "spring-clean", "instance-guide" }) |name| {
        const r = try h.run(&.{ "skill", "show", name }, "", 0);
        if (r.stdout.len < 100) return error.EmptyGuide;
        try equal("", r.stderr);
    }
    const brief = try h.run(&.{ "prompt", "show", "worker-brief" }, "", 0);
    try contains(brief.stdout, try h.path("home"));
    const before = try h.effects();
    _ = try h.run(&.{ "skill", "show", "unknown" }, "", 2);
    try equal(before, try h.effects());
}
fn skillInstall(h: *Harness) !void {
    const target = try h.path("output/skills");
    _ = try h.run(&.{ "skill", "setup", "--target", target }, "", 0);
    try contains(try h.read("output/skills/tell-jeeves/SKILL.md"), "jeeves skill show tell-jeeves");
    _ = try h.run(&.{ "skill", "setup", "--target", target }, "", 0);
    try Dir.cwd().writeFile(h.io, .{ .sub_path = try h.path("output/skills/tell-jeeves/SKILL.md"), .data = "operator edit\n" });
    _ = try h.run(&.{ "skill", "setup", "--target", target }, "", 1);
    try equal("operator edit\n", try h.read("output/skills/tell-jeeves/SKILL.md"));
}
fn remote(h: *Harness) !void {
    try h.env.put("JEEVES_HOST", "synthetic.invalid");
    try h.env.put("JEEVES_REMOTE_BIN", "/synthetic/jeeves");
    try h.env.put("JEEVES_HOME", "/synthetic/home with spaces");
    try h.env.put("JEEVES_SSH", try h.path("tools/ssh"));
    const before = try h.effects();
    const r = try h.run(&.{ "tasks", "--json" }, "", 1);
    try contains(r.stdout, "no local fallback");
    try equal(before, try h.effects());
    try h.env.put("JEEVES_REMOTE_BIN", "relative-not-allowed");
    try contains((try h.run(&.{"tasks"}, "", 1)).stderr, "absolute");
}
fn intake(h: *Harness) !void {
    try h.write("br-response", "{\"id\":\"synthetic.1\"}\n");
    for ([_][]const u8{ "--track", "--drive" }) |mode| {
        const r = try h.run(&.{ "intake", mode, "--title", "A saved request", "--brief", "Outcome: retain this request.", "--no-project" }, "", 0);
        try contains(r.stdout, "synthetic.1");
    }
    const events_ = try h.run(&.{"events"}, "", 0);
    try contains(events_.stdout, "\"mode\":\"track\"");
    try contains(events_.stdout, "\"mode\":\"drive\"");
    const before = try h.effects();
    _ = try h.run(&.{ "intake", "--track", "--drive", "--title", "Ambiguous", "--brief", "Do not file" }, "", 2);
    try equal(before, try h.effects());
}
fn intakeDrop(h: *Harness) !void {
    try h.write("br-response", "{\"id\":\"synthetic.drop\"}\n");
    const r = try h.run(&.{ "intake", "--drop", "--title", "Stop tracking synthetic", "--brief", "-", "--words", "Drop synthetic", "--no-project" }, "Keep the repository and reports.\n", 0);
    const response = (try std.json.parseFromSlice(Value, h.a, r.stdout, .{})).value;
    try equal("synthetic.drop", response.object.get("id").?.string);
    try equal("drop", response.object.get("mode").?.string);
    try contains(try h.read("state/events.jsonl"), "\"mode\":\"drop\"");
    // Compare the complete filesystem and tool effects, not only the reply.
    try contains(try h.evidence(), "jeeves:inbox,jeeves:drop");
}
fn intercomRefusal(h: *Harness) !void {
    const before = try h.effects();
    try contains((try h.run(&.{ "intercom", "listen" }, "", 1)).stderr, "installed pi-intercom client/tsx contract missing");
    // Native Zig client checks control.sock without needing Node/pi-intercom files.
    try contains((try h.run(&.{ "intercom", "list" }, "", 1)).stderr, "listener is not running");
    _ = try h.run(&.{ "intercom", "send" }, "", 2);
    _ = try h.run(&.{ "intercom", "unknown" }, "", 2);
    // An unsuccessful client command must not manufacture a listener or inbox.
    const after = try h.effects();
    try equal(before, after);
}
fn ownershipRefusals(h: *Harness) !void {
    try h.env.put("JEEVES_DEPUTY", "alpha");
    for ([_][]const []const u8{ &.{ "deputy", "beta", "epic.1" }, &.{ "release", "beta" }, &.{"restart"}, &.{"stop"}, &.{"watchdog"}, &.{"start"} }) |args| {
        const before = try h.effects();
        try contains((try h.run(args, "", 1)).stderr, "main manager");
        try equal(before, try h.effects());
    }
}
fn restartRefusal(h: *Harness) !void {
    try contains((try h.run(&.{"restart"}, "", 1)).stderr, "handoff.md");
    try h.write("home/projects/jeeves/handoff.md", "uncommitted handoff\n");
    try contains((try h.run(&.{"restart"}, "", 1)).stderr, "commit");
    _ = try h.run(&.{ "restart", "--finish-pid", "42" }, "", 2);
}
fn herdrRefusal(h: *Harness) !void {
    try h.config("herdr");
    try h.write("state/startup.lock", "");
    const before = try h.effects();
    const r = try h.run(&.{"start"}, "", 1);
    try contains(r.stderr, "Herdr");
    // No caller pane means no server bootstrap, terminal scope or manager receipt.
    try equal(before, try h.effects());
}
fn watch(h: *Harness) !void {
    _ = try h.run(&.{ "watch", "--checks", "2", "--interval", "0" }, "", 0);
    const hb = try json(h.a, try h.read("state/heartbeat.json"));
    if (!hb.object.get("enabled").?.bool or hb.object.get("ready").?.integer != 0) return error.HeartbeatContract;
    try equal("", (try h.run(&.{"events"}, "", 0)).stdout);
}
fn inventories(h: *Harness) !void {
    try h.write("home/.beads/issues.jsonl", "");
    const local = try h.run(&.{ "local-changes", "--json" }, "", 0);
    const value = try json(h.a, local.stdout);
    if (value.object.get("repositories").?.array.items.len != 1) return error.LocalInventory;
    try contains(local.stdout, "not a jj or Git repository");
    try contains((try h.run(&.{"local-changes"}, "", 0)).stdout, "| Repository |");
    const before = try h.effects();
    const result = try h.run(&.{"housekeeping"}, "", 0);
    try contains(result.stdout, "\"workspaces\"");
    try equal(before, try h.effects());
}
fn projectsWatch(h: *Harness) !void {
    try h.write("state/projects-watch.lock", "");
    try h.write("home/.jj/repo-marker", "fixture repository\n");
    try h.write("home/projects/alpha/progress.md", "# Alpha\n\n## Unread\n\n## Log\n");
    const before = try h.effects();
    try equal("", (try h.run(&.{ "projects-watch", "--poll", "0", "--checks", "2" }, "", 0)).stdout);
    try equal(before, try h.effects());
}
fn learningRefusal(h: *Harness) !void {
    try Dir.cwd().createDirPath(h.io, try h.path("state/session-learning"));
    var dir = try Dir.cwd().openDir(h.io, try h.path("state/session-learning"), .{});
    defer dir.close(h.io);
    try dir.setPermissions(h.io, .fromMode(0o700));
    try h.write("state/session-learning/job.lock", "");
    const before = try h.effects();
    try contains((try h.run(&.{ "session-learning", "check" }, "", 1)).stderr, "session-learning.json");
    try equal(before, try h.effects());
}
fn initHome(h: *Harness) !void {
    const target = try h.path("output/new-home");
    const r = try h.run(&.{ "init", "--source-root", try h.path("repositories"), target }, "", 0);
    try contains(r.stdout, target);
    const config_ = try json(h.a, try h.read("output/new-home/config/jeeves.json"));
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(target, &digest, .{});
    const hex = std.fmt.bytesToHex(digest, .lower);
    try equal(try std.fmt.allocPrint(h.a, "jeeves-{s}", .{hex[0..16]}), config_.object.get("identity").?.object.get("session_id").?.string);
    try contains(try h.read("output/new-home/projects/INDEX.md"), "| Project |");
    const before = try h.effects();
    _ = try h.run(&.{ "init", target }, "", 1);
    try equal(before, try h.effects());
}
fn doctor(h: *Harness) !void {
    const before = try h.effects();
    const r = try h.invoke(&.{"doctor"}, "");
    switch (r.term) {
        .exited => |c| if (c != 0 and c != 1) return error.DoctorExit,
        else => return error.DoctorExit,
    }
    try contains(r.stdout, "Node");
    try contains(r.stdout, "Rex");
    try equal(before, try h.effects());
}
fn extract(h: *Harness, message: []const u8) !void {
    const row = try std.json.Stringify.valueAlloc(h.a, .{ .timestamp = "2026-11-16T12:00:00Z", .message = .{ .role = "user", .content = message } }, .{});
    try h.write("sessions/audit.jsonl", try std.fmt.allocPrint(h.a, "{s}\n", .{row}));
    const r = try h.run(&.{ "session-learning", "extract", "--since", "2026-11-16T00:00:00Z", "--until", "2026-11-17T00:00:00Z", "--pi-root", try h.path("sessions"), "--out", try h.path("output/extract") }, "", 0);
    const summary = try json(h.a, r.stdout);
    const inventory = try json(h.a, try h.read("output/extract/inventory.json"));
    if (summary.object.get("files").?.integer != @as(i64, @intCast(inventory.object.get("files").?.array.items.len))) return error.ExtractionInventoryCount;
    // The independent output/effect oracle owns exact digest text assertions.
    // Extraction must never mutate the selected source.
    try equal(try std.fmt.allocPrint(h.a, "{s}\n", .{row}), try h.read("sessions/audit.jsonl"));
}
fn extractAccount(h: *Harness) !void {
    try extract(h, "accountnozzle is ordinary prose");
}
fn extractKey(h: *Harness) !void {
    try extract(h, "first.keyboard then sensitive.key!");
}
fn extractBearer(h: *Harness) !void {
    try extract(h, "Bearer\x0copaque-session-value");
}
fn extractSpace(h: *Harness) !void {
    try extract(h, "\u{a0}");
}
fn extractNormal(h: *Harness) !void {
    try extract(h, "normal plain message");
}
fn beadsProbe(h: *Harness, response: []const u8) !void {
    try h.write("br-response", response);
    const before = try h.effects();
    const r = try h.invoke(&.{ "tasks", "--json" }, "");
    // Both successful data and rejected envelopes remain all-or-nothing JSON.
    switch (r.term) {
        .exited => |c| switch (c) {
            0 => {
                _ = try json(h.a, r.stdout);
                try equal("", r.stderr);
            },
            1 => {
                try equal("", r.stderr);
                try equal("runtime_error", (try json(h.a, r.stdout)).object.get("status").?.string);
            },
            else => return error.BeadsProbeExit,
        },
        else => return error.BeadsProbeExit,
    }
    try equal(before, try h.effects());
}
fn beadsObject(h: *Harness) !void {
    try beadsProbe(h, "{}");
}
fn beadsNull(h: *Harness) !void {
    try beadsProbe(h, "null");
}
fn beadsIssuesNull(h: *Harness) !void {
    try beadsProbe(h, "{\"issues\":null}");
}
fn beadsUpperEnvelope(h: *Harness) !void {
    try beadsProbe(h, "{\"ISSUES\":[]}");
}
fn beadsUpperFields(h: *Harness) !void {
    try beadsProbe(h, "[{\"ID\":\"synthetic-1\",\"TITLE\":\"Case-folded title\"}]");
}
fn credentials(h: *Harness) !void {
    try h.write(".git/HEAD", "ref: refs/heads/synthetic\n");
    const token = "eyJabcdefgh.abcdefgh.abcdefgh-";
    try h.write(".pi/agent/sessions/jwt.jsonl", "{\"timestamp\":\"2026-11-16T12:00:00Z\",\"message\":{\"content\":\"" ++ token ++ "\"}}\n");
    const before = try h.effects();
    const r = try h.run(&.{ "spring-clean", "--section", "credentials" }, "", 0);
    if (std.mem.indexOf(u8, r.stdout, token) != null) return error.CredentialDisclosure;
    try contains(r.stdout, "fingerprint");
    try equal(before, try h.effects());
}
fn duration(h: *Harness) !void {
    const before = try h.effects();
    const r = try h.invoke(&.{ "spring-clean", "--section", "credentials", "--since", ".5ns.5ns" }, "");
    switch (r.term) {
        .exited => |c| if (c != 0 and c != 2) return error.DurationExit,
        else => return error.DurationExit,
    }
    try equal(before, try h.effects());
}
fn installedPackage(h: *Harness) !void {
    for ([_][]const u8{ "missing-package/broker/client.ts", "missing-package/broker/spawn.ts", "missing-package/config.ts", "tsx/dist/loader.mjs" }) |path_| try h.write(path_, "// Synthetic prerequisite. Never contacts a broker.\n");
}
fn startManager(h: *Harness) !void {
    try installedPackage(h);
    const first = try h.run(&.{"start"}, "", 0);
    try contains(first.stdout, "\"phase\":\"launched\"");
    const receipt = try json(h.a, try h.read("state/manager.json"));
    try equal("launched", receipt.object.get("phase").?.string);
    try equal("rex", receipt.object.get("terminal").?.object.get("backend").?.string);
    const state_ = try json(h.a, try h.read("output/rex-state.json"));
    if (state_.object.get("observed_intents").?.integer != 1) return error.MissingDurableIntent;
}
fn managerLifecycle(h: *Harness) !void {
    try startManager(h);
    try contains((try h.run(&.{"start"}, "", 0)).stdout, "existing-unmanaged-claude");
    const transport = try json(h.a, try h.read("output/rex-state.json"));
    if (transport.object.get("windows").?.array.items.len != 1) return error.DuplicateManager;
    try contains((try h.run(&.{ "status", "--json" }, "", 0)).stdout, "existing-unmanaged-claude");
    try h.write("state/heartbeat.json", try std.json.Stringify.valueAlloc(h.a, .{ .terminal = .{ .backend = "rex", .server = "unix:///synthetic.sock" }, .enabled = true, .pid = std.c.getpid(), .session_id = "session:1", .block_id = "block:1" }, .{}));
    const status = try json(h.a, (try h.run(&.{ "status", "--json" }, "", 0)).stdout);
    try equal("running", status.object.get("manager").?.object.get("phase").?.string);
    const owned = try h.read("state/terminal.json");
    try h.write("rex-mode", "other-server");
    try contains((try h.run(&.{ "status", "--json" }, "", 1)).stdout, "pinned ownership");
    try equal(owned, try h.read("state/terminal.json"));
    try h.config("herdr");
    try contains((try h.run(&.{"start"}, "", 1)).stderr, "conflicts");
}
fn rexAmbiguity(h: *Harness) !void {
    try h.write("rex-mode", "duplicate-sessions");
    try contains((try h.run(&.{"start"}, "", 1)).stderr, "multiple");
    const files = try h.effects();
    if (std.mem.indexOf(u8, files, "manager.json") != null) return error.AmbiguousLaunchReceipt;
    try h.write("rex-mode", "remote");
    try contains((try h.run(&.{"start"}, "", 1)).stderr, "local");
}
fn uncertainLaunch(h: *Harness) !void {
    try installedPackage(h);
    try h.write("rex-mode", "fail-after-create");
    const failure = try h.invoke(&.{"start"}, "");
    switch (failure.term) {
        .exited => |c| if (c != 1) return error.UncertainLaunchExit,
        else => return error.UncertainLaunchExit,
    }
    try contains(failure.stderr, "synthetic failure after terminal creation");
    const intent = try json(h.a, try h.read("state/manager.json"));
    try equal("launching", intent.object.get("phase").?.string);
    try h.write("rex-mode", "");
    try contains((try h.run(&.{"start"}, "", 0)).stdout, "existing-unmanaged-claude");
    const transport = try json(h.a, try h.read("output/rex-state.json"));
    if (transport.object.get("windows").?.array.items.len != 1) return error.DuplicateLaunchAfterUncertainty;
}
fn closedLaunch(h: *Harness) !void {
    try startManager(h);
    // The pane exists without a manager: the launch can still appear, so the brake holds.
    try h.write("rex-mode", "idle-shell");
    const before = try h.effects();
    const refusal = (try h.run(&.{"start"}, "", 1)).stderr;
    try contains(refusal, "recent launch is not visible yet; inspect the terminal before retrying. Startup blocks a duplicate launch for 300 seconds (startup.grace_seconds)");
    try contains(refusal, " seconds remain");
    try equal(before, try h.effects());
    try h.write("rex-mode", "moved-tab");
    try contains((try h.run(&.{"start"}, "", 1)).stderr, "recent launch is not visible yet");
    try equal(before, try h.effects());
    try h.write("rex-mode", "other-session-error");
    try contains((try h.run(&.{"start"}, "", 1)).stderr, "synthetic failure inspecting the second session");
    try equal(before, try h.effects());
    try h.write("rex-mode", "idle-shell");
    // The operator closed the tab: the recorded pane is gone, so start proceeds at once.
    try h.write("output/rex-state.json", "{\"exists\":true,\"next\":2,\"windows\":[],\"observed_intents\":1}");
    try contains((try h.run(&.{"start"}, "", 0)).stdout, "\"block_id\":\"block:2\"");
    // The operator closed the whole session.
    try h.write("output/rex-state.json", "{\"exists\":false,\"next\":3,\"windows\":[],\"observed_intents\":2}");
    try contains((try h.run(&.{"start"}, "", 0)).stdout, "\"block_id\":\"block:3\"");
    const transport = try json(h.a, try h.read("output/rex-state.json"));
    if (transport.object.get("observed_intents").?.integer != 3 or transport.object.get("windows").?.array.items.len != 1) return error.ClosedLaunchRecovery;

    try h.write("output/rex-state.json", "{\"exists\":false,\"next\":4,\"windows\":[],\"observed_intents\":3}");
    try h.write("rex-mode", "fail-before-create");
    try contains((try h.run(&.{"start"}, "", 1)).stderr, "synthetic failure before terminal creation");
    const intent = try h.read("state/manager.json");
    try contains(intent, "\"phase\": \"launching\"");
    try h.write("rex-mode", "");
    const pending = (try h.run(&.{"start"}, "", 1)).stderr;
    try contains(pending, "a launch intent has no confirmed pane");
    try contains(pending, "jeeves stop");
    try contains(pending, " seconds remain");
    try equal(intent, try h.read("state/manager.json"));
    const cleared = try json(h.a, (try h.run(&.{"stop"}, "", 0)).stdout);
    try equal("cleared", cleared.object.get("phase").?.string);
    if (cleared.object.get("tab_closed").?.bool) return error.ClosedUnconfirmedTab;
    try contains((try h.run(&.{"start"}, "", 0)).stdout, "\"block_id\":\"block:4\"");
}
fn windowCount(h: *Harness) !usize {
    return (try json(h.a, try h.read("output/rex-state.json"))).object.get("windows").?.array.items.len;
}
fn stopStandin(h: *Harness, exe: []const u8) !std.posix.pid_t {
    const spawned = try std.process.run(h.a, h.io, .{ .argv = &.{ "/bin/sh", "-c", "\"$0\" 120 >/dev/null 2>&1 & echo $!", exe } });
    return std.fmt.parseInt(std.posix.pid_t, std.mem.trim(u8, spawned.stdout, " \n"), 10);
}
fn stopManager(h: *Harness) !void {
    try contains((try h.run(&.{"stop"}, "", 0)).stdout, "\"phase\":\"not-running\"");
    try contains((try h.run(&.{ "stop", "extra" }, "", 2)).stderr, "unexpected arguments");
    try startManager(h);
    // The receipt names an unrelated process. Only the checked live PID may be signalled.
    const unrelated = try stopStandin(h, "/bin/sleep");
    defer std.posix.kill(unrelated, .KILL) catch {};
    var receipt = try json(h.a, try h.read("state/manager.json"));
    try receipt.object.put(h.a, "pid", .{ .integer = unrelated });
    const receipt_bytes = try std.json.Stringify.valueAlloc(h.a, receipt, .{});
    try h.write("state/manager.json", receipt_bytes);
    const standin = try h.path("standin/claude");
    try Dir.cwd().createDirPath(h.io, std.fs.path.dirname(standin).?);
    try Dir.cwd().symLink(h.io, "/bin/sleep", standin, .{});
    const pid = try stopStandin(h, standin);
    defer std.posix.kill(pid, .KILL) catch {};
    try h.write("rex-foreground-pid", try std.fmt.allocPrint(h.a, "{d}", .{pid}));
    try h.env.put("REX_BLOCK", "block:1");
    const before = try h.effects();
    try contains((try h.run(&.{"stop"}, "", 1)).stderr, "inside the manager pane");
    try equal(before, try h.effects());
    try std.posix.kill(pid, @fromBackingInt(@intCast(0)));
    try h.env.put("REX_BLOCK", "block:elsewhere");
    const original_tab = try h.read("output/rex-state.json");
    const extra_pane = try std.mem.replaceOwned(u8, h.a, original_tab, "{\"block_id\":\"block:1\"}", "{\"block_id\":\"block:1\"},{\"block_id\":\"block:extra\"}");
    try h.write("output/rex-state.json", extra_pane);
    try contains((try h.run(&.{"stop"}, "", 1)).stderr, "manager tab contains other panes");
    try equal(receipt_bytes, try h.read("state/manager.json"));
    try equal(extra_pane, try h.read("output/rex-state.json"));
    try std.posix.kill(pid, @fromBackingInt(@intCast(0)));
    try h.write("output/rex-state.json", original_tab);
    const stopped = try json(h.a, (try h.run(&.{"stop"}, "", 0)).stdout);
    try std.posix.kill(unrelated, @fromBackingInt(@intCast(0)));
    try equal("stopped", stopped.object.get("phase").?.string);
    try equal("block:1", stopped.object.get("block_id").?.string);
    if (stopped.object.get("pid").?.integer != pid or !stopped.object.get("tab_closed").?.bool) return error.StopReceipt;
    if (std.posix.kill(pid, @fromBackingInt(@intCast(0)))) |_| return error.ManagerSurvivedStop else |err| if (err != error.ProcessNotFound) return err;
    if (try windowCount(h) != 0) return error.ManagerTabLeftOpen;
    if (std.mem.indexOf(u8, try h.effects(), "manager.json") != null) return error.ReceiptLeftBehind;
    // A stop clears the startup brake: the next start launches at once.
    try Dir.cwd().deleteFile(h.io, try h.path("rex-foreground-pid"));
    try contains((try h.run(&.{"start"}, "", 0)).stdout, "\"block_id\":\"block:2\"");
    // The manager died but its tab stayed open: stop clears the receipt and the tab.
    try h.write("rex-mode", "idle-shell");
    const cleared = try json(h.a, (try h.run(&.{"stop"}, "", 0)).stdout);
    try equal("cleared", cleared.object.get("phase").?.string);
    if (!cleared.object.get("tab_closed").?.bool or try windowCount(h) != 0) return error.DeadManagerTabLeftOpen;
    if (std.mem.indexOf(u8, try h.effects(), "manager.json") != null) return error.ReceiptLeftBehind;
    try contains((try h.run(&.{"stop"}, "", 0)).stdout, "\"phase\":\"not-running\"");

    // A stale receipt can go, but a pane reused for other work must stay.
    try h.write("rex-mode", "");
    try contains((try h.run(&.{"start"}, "", 0)).stdout, "\"block_id\":\"block:3\"");
    const stale = try h.read("state/manager.json");
    try h.write("rex-mode", "other-work");
    const lock_path = try h.path("state/watch.lock");
    const config_bytes = try h.read("home/config/jeeves.json");
    var config_ = try json(h.a, config_bytes);
    try config_.object.put(h.a, "restart", try json(h.a, "{\"timeout_seconds\":1}"));
    try h.write("home/config/jeeves.json", try std.json.Stringify.valueAlloc(h.a, config_, .{}));
    // A directory at the lock path makes open fail, not flock contend.
    try Dir.cwd().deleteFile(h.io, lock_path);
    try Dir.cwd().createDir(h.io, lock_path, .default_dir);
    const lock_error = try h.run(&.{"stop"}, "", 1);
    try contains(lock_error.stderr, "watch.lock: is a directory");
    try equal(stale, try h.read("state/manager.json"));
    try Dir.cwd().deleteDir(h.io, lock_path);
    const reused = try json(h.a, (try h.run(&.{"stop"}, "", 0)).stdout);
    try equal("cleared", reused.object.get("phase").?.string);
    try contains(reused.object.get("note").?.string, "foreground work");
    if (reused.object.get("tab_closed").?.bool or try windowCount(h) != 1) return error.ClosedReusedTab;
    if (std.mem.indexOf(u8, try h.effects(), "manager.json") != null) return error.ReceiptLeftBehind;

    // An explicitly absent foreground is safe to close.
    try h.write("state/manager.json", stale);
    try h.write("rex-mode", "no-foreground");
    const empty = try json(h.a, (try h.run(&.{"stop"}, "", 0)).stdout);
    if (!empty.object.get("tab_closed").?.bool or try windowCount(h) != 0) return error.EmptyTabLeftOpen;

    // The terminal can reject the close after the manager and its receipt are gone.
    try h.write("rex-mode", "");
    try contains((try h.run(&.{"start"}, "", 0)).stdout, "\"block_id\":\"block:4\"");
    // Keep the terminated manager as our child until stop returns. Its PID
    // still exists as a zombie, but that must not block stop's teardown.
    var manager = try std.process.spawn(h.io, .{ .argv = &.{ standin, "120" }, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore });
    defer manager.kill(h.io);
    const zombie_pid = try std.fmt.allocPrint(h.a, "{d}", .{manager.id.?});
    try h.write("rex-foreground-pid", zombie_pid);
    try h.write("rex-mode", "close-error");
    const close_error = try json(h.a, (try h.run(&.{"stop"}, "", 0)).stdout);
    try equal("stopped", close_error.object.get("phase").?.string);
    try contains(close_error.object.get("note").?.string, "synthetic tab close failure");
    if (close_error.object.get("tab_closed").?.bool or try windowCount(h) != 1) return error.CloseFailureNotReported;
    const ps = try std.process.run(h.a, h.io, .{ .argv = &.{ "/bin/ps", "-p", zombie_pid, "-o", "stat=" } });
    if (!std.mem.startsWith(u8, std.mem.trimStart(u8, ps.stdout, " \t"), "Z")) return error.ManagerDidNotBecomeZombie;
    switch (try manager.wait(h.io)) {
        .signal => |signal| if (signal != .TERM) return error.WrongManagerSignal,
        else => return error.WrongManagerSignal,
    }
    if (std.mem.indexOf(u8, try h.effects(), "manager.json") != null) return error.ReceiptLeftBehind;
}
fn interview(h: *Harness) !void {
    try startManager(h);
    const receipt = try h.read("state/manager.json");
    const r = try h.run(&.{ "new", "Synthetic topic", "--no-project" }, "", 0);
    try contains(r.stdout, "window:2");
    try equal(receipt, try h.read("state/manager.json"));
    const transport = try json(h.a, try h.read("output/rex-state.json"));
    const windows = transport.object.get("windows").?.array.items;
    if (windows.len != 2) return error.InterviewTabCount;
    try equal("Jeeves intake: Synthetic topic", windows[1].object.get("label").?.string);
}
fn closeDeputyFixture(h: *Harness) !void {
    var transport = try json(h.a, try h.read("output/rex-state.json"));
    var windows = &transport.object.getPtr("windows").?.array;
    var n: usize = 0;
    while (n < windows.items.len) {
        if (std.mem.eql(u8, windows.items[n].object.get("label").?.string, "Jeeves deputy: alpha")) _ = windows.orderedRemove(n) else n += 1;
    }
    try h.write("output/rex-state.json", try std.json.Stringify.valueAlloc(h.a, transport, .{}));
}
fn deputyLifecycle(h: *Harness) !void {
    try startManager(h);
    try h.write("home/projects/alpha/progress.md", "# Alpha\n\n## Unread\n\n## Log\n");
    try h.write("output/ledger.json", "[{\"id\":\"epic\",\"issue_type\":\"epic\"},{\"id\":\"epic.1\",\"status\":\"in_progress\",\"assignee\":\"jeeves\"},{\"id\":\"epic.2\",\"status\":\"closed\",\"assignee\":\"jeeves-alpha\"}]");
    const appointed = try h.run(&.{ "deputy", "alpha", "epic", "--projects", "alpha" }, "", 0);
    try contains(appointed.stdout, "epic.1");
    const rows = (try json(h.a, try h.read("output/ledger.json"))).array.items;
    try equal("jeeves-alpha", rows[1].object.get("assignee").?.string);
    try contains(try h.read("state/deputies/alpha/projects.json"), "alpha");
    try contains((try h.run(&.{ "release", "alpha" }, "", 1)).stderr, "Close the deputy tab");
    try closeDeputyFixture(h);
    const released = try h.run(&.{ "release", "alpha" }, "", 0);
    try contains(released.stdout, "epic.1");
    const final = (try json(h.a, try h.read("output/ledger.json"))).array.items;
    try equal("jeeves", final[1].object.get("assignee").?.string);
    try equal("closed", final[2].object.get("status").?.string);
    try equal("jeeves-alpha", final[2].object.get("assignee").?.string);
    if (final[0].object.get("labels").?.array.items.len != 0) return error.OwnershipLabelNotReleased;
}
fn watchdogIdle(h: *Harness) !void {
    try equal("{\"phase\":\"idle\"}\n", (try h.run(&.{"watchdog"}, "", 0)).stdout);
}
fn validatedWatchdog(h: *Harness) !void {
    const result = try h.run(&.{"watchdog"}, "", 0);
    const run_ = try json(h.a, result.stdout);
    const id = run_.object.get("run").?.string;
    // Go uses six crypto/rand bytes encoded as twelve lowercase hex digits.
    if (id.len != 12) return error.WatchdogRunFormat;
    for (id) |c| if (!std.ascii.isDigit(c) and !(c >= 'a' and c <= 'f')) return error.WatchdogRunFormat;
    const receipt = try json(h.a, try h.read("state/watchdog.json"));
    try equal(id, receipt.object.get("run").?.string);
    try equal("launched", receipt.object.get("phase").?.string);
    try equal(run_.object.get("block_id").?.string, receipt.object.get("block_id").?.string);
    var dir = try Dir.cwd().openDir(h.io, try h.path("calls"), .{ .iterate = true });
    defer dir.close(h.io);
    var it = dir.iterate();
    var found = false;
    while (try it.next(h.io)) |entry| {
        const call = try json(h.a, try dir.readFileAlloc(h.io, entry.name, h.a, .limited(1024 * 1024)));
        const argv = call.object.get("args").?.array.items;
        const expected_session = try derivedSession(h, receipt.object.get("agent").?.object.get("program").?.string, try std.fmt.allocPrint(h.a, "jeeves-watchdog-{s}", .{id}));
        try equal(expected_session, receipt.object.get("agent_session_id").?.string);
        for (argv, 0..) |arg, n| {
            if (arg != .string or !std.mem.eql(u8, arg.string, "--session-id") or n + 1 >= argv.len) continue;
            if (!std.mem.eql(u8, expected_session, argv[n + 1].string)) continue;
            const prompt = argv[argv.len - 1].string;
            const begin = (std.mem.lastIndexOf(u8, prompt, "```json\n") orelse return error.WatchdogPromptEnvelope) + "```json\n".len;
            const end = std.mem.indexOfPos(u8, prompt, begin, "\n```") orelse return error.WatchdogPromptEnvelope;
            const embedded = try json(h.a, prompt[begin..end]);
            try equal(id, embedded.object.get("run").?.string);
            try equal("launching", embedded.object.get("phase").?.string);
            found = true;
        }
    }
    if (!found) return error.WatchdogPromptRunMismatch;
    // Register normalization only after stdout, receipt and prompt agree.
    for (h.run_ids.items) |prior| if (std.mem.eql(u8, prior, id)) return error.ReusedRandomRunId;
    try h.run_ids.append(id);
}
fn watchdogActive(h: *Harness) !void {
    try startManager(h);
    try h.write("output/ledger.json", "[{\"id\":\"work.1\",\"status\":\"in_progress\",\"assignee\":\"jeeves\"},{\"id\":\"parked\",\"status\":\"in_progress\",\"assignee\":\"jeeves\",\"labels\":[\"jeeves:needs-you\"]}]");
    try validatedWatchdog(h);
    const first = try json(h.a, try h.read("state/watchdog.json"));
    const selected = first.object.get("tasks").?.array.items;
    if (selected.len != 1) return error.WatchdogParkedWork;
    try equal("work.1", selected[0].object.get("id").?.string);
    try validatedWatchdog(h);
    const transport = try json(h.a, try h.read("output/rex-state.json"));
    if (transport.object.get("windows").?.array.items.len != 2) return error.WatchdogReplacementLeak;
    var tampered = try json(h.a, try h.read("state/watchdog.json"));
    tampered.object.getPtr("block_id").?.* = .{ .string = "wrong-pane" };
    try h.write("state/watchdog.json", try std.json.Stringify.valueAlloc(h.a, tampered, .{}));
    const before = try h.effects();
    try contains((try h.run(&.{"watchdog"}, "", 1)).stderr, "unowned or altered");
    try equal(before, try h.effects());
}
fn springSections(h: *Harness) !void {
    try h.write(".agents/skills/synthetic/SKILL.md", "# Synthetic skill\n");
    try h.write(".claude.json", "{\"mcpServers\":{\"synthetic\":{\"command\":\"/synthetic/not-installed\"}}}");
    try h.write("Library/LaunchAgents/synthetic.plist", "<plist><dict><key>Label</key><string>synthetic.fixture</string><key>Program</key><string>/synthetic/not-installed</string></dict></plist>");
    try h.write(".npm/cache/synthetic", "synthetic cache\n");
    try h.write(".git/HEAD", "ref: refs/heads/synthetic\n");
    try h.write(".pi/agent/sessions/synthetic.jsonl", "{\"timestamp\":\"2026-11-16T12:00:00Z\",\"message\":{\"content\":\"ghp_Ab7QAb7QAb7QAb7QAb7QAb7Q\"}}\n");
    const before = try h.effects();
    for ([_][]const u8{ "skills", "mcp_servers", "processes", "other", "credentials" }) |section| {
        const report = try json(h.a, (try h.run(&.{ "spring-clean", "--section", section }, "", 0)).stdout);
        if (report.object.get("sections").?.object.get(section).?.array.items.len == 0) return error.UnexercisedSpringSection;
    }
    const all = try h.run(&.{"spring-clean"}, "", 0);
    const report = try json(h.a, all.stdout);
    if (report.object.get("sections").?.object.count() != 5) return error.SpringAllSections;
    if (std.mem.indexOf(u8, all.stdout, "ghp_Ab7QAb7QAb7QAb7QAb7QAb7Q") != null) return error.CredentialDisclosure;
    try equal(before, try h.effects());
}
fn herdrStatus(h: *Harness) !void {
    try h.config("herdr");
    try h.env.put("HERDR_ENV", "1");
    try h.env.put("HERDR_PANE_ID", "pane:caller-alias");
    // This symbolic scope reaches only the fake CLI. There is no real server.
    try h.env.put("HERDR_SOCKET_PATH", "/synthetic/jeeves-herdr.sock");
    const before = try h.effects();
    const result = try json(h.a, (try h.run(&.{ "status", "--json" }, "", 0)).stdout);
    try equal("herdr", result.object.get("terminal").?.object.get("backend").?.string);
    try equal("existing-unmanaged-claude", result.object.get("manager").?.object.get("phase").?.string);
    try equal("pane:manager", result.object.get("manager").?.object.get("block_id").?.string);
    try equal(before, try h.effects());
    try h.write("herdr-mode", "wrong-id");
    try contains((try h.run(&.{ "status", "--json" }, "", 1)).stdout, "invalid or failed Herdr");
    try h.write("herdr-mode", "moved-pane");
    try contains((try h.run(&.{ "status", "--json" }, "", 1)).stdout, "Herdr");
    try equal(before, try h.effects());
}
fn intercomWiring(h: *Harness) !void {
    try installedPackage(h);
    try equal("synthetic bridge output\n", (try h.run(&.{ "intercom", "listen" }, "", 0)).stdout);
    const lock = try Dir.cwd().createFile(h.io, try h.path("state/intercom/listen.lock"), .{ .lock = .exclusive, .lock_nonblocking = true });
    defer lock.close(h.io);
    const blocked = try h.run(&.{ "intercom", "listen" }, "", 1);
    try contains(blocked.stderr, "another process holds");
    const context = try json(h.a, try h.read("output/node-context.json"));
    try equal("synthetic-manager", context.object.get("session_id").?.string);
    try equal(try h.path("home"), context.object.get("root").?.string);
    try equal(try h.path("state"), context.object.get("state_dir").?.string);
    try h.env.put("JEEVES_DEPUTY", "alpha");
    _ = try h.run(&.{ "intercom", "listen" }, "", 0);
    const deputy = try json(h.a, try h.read("output/node-context.json"));
    try equal("synthetic-manager-deputy-alpha", deputy.object.get("session_id").?.string);
    try equal(try h.path("state/deputies/alpha"), deputy.object.get("state_dir").?.string);
}
fn learningFixture(h: *Harness) !void {
    try h.write("sessions/reviewable.jsonl", "{\"timestamp\":\"2026-11-16T12:00:00Z\",\"message\":{\"role\":\"user\",\"content\":\"lasting review evidence\"}}\n");
    try h.write("output/learning-workspace/.jj/marker", "fixture\n");
    try h.write("output/local-policy", "synthetic local policy\n");
    try h.write("output/rem-guide", "synthetic guide, never executed\n");
    try h.write("output/global-policy", "synthetic global policy\n");
    const hash = fingerprint("synthetic global policy\n");
    try h.write("home/config/session-learning.json", try std.json.Stringify.valueAlloc(h.a, .{
        .enabled = true,
        .workspace = try h.path("output/learning-workspace"),
        .session_label = "Jeeves",
        .coordinator = "Synthetic coordinator",
        .persona = "synthetic-persona",
        .sources = .{ .pi = try h.path("sessions") },
        .initial_since = "2000-01-01T00:00:00Z",
        .output_dir = try h.path("output/reviews"),
        .rem_skill_path = try h.path("output/rem-guide"),
        .local_policy = try h.path("output/local-policy"),
        .global_policy = try h.path("output/global-policy"),
        .global_policy_sha256 = &hash,
        .tools = .{ .rem = "must-never-execute-rem" },
    }, .{}));
    try h.env.put("FIXTURE_NOW", "1800000000");
    try contains((try h.run(&.{ "session-learning", "check" }, "", 0)).stdout, "\"phase\":\"not-idle\"");
    try h.env.put("FIXTURE_NOW", "1800007200");
}
fn agentConfig(h: *Harness, manager: []const u8, worker: []const u8, manager_model: ?[]const u8, worker_model: ?[]const u8, manager_thinking: ?[]const u8, worker_thinking: ?[]const u8, deputy_model: ?[]const u8, deputy_thinking: ?[]const u8, watchdog_model: ?[]const u8, watchdog_thinking: ?[]const u8) !void {
    var manager_agent: std.json.ObjectMap = .{};
    try manager_agent.put(h.a, "program", .{ .string = manager });
    if (manager_model) |value| try manager_agent.put(h.a, "model", .{ .string = value });
    if (manager_thinking) |value| try manager_agent.put(h.a, "thinking", .{ .string = value });
    var worker_agent: std.json.ObjectMap = .{};
    try worker_agent.put(h.a, "program", .{ .string = worker });
    if (worker_model) |value| try worker_agent.put(h.a, "model", .{ .string = value });
    if (worker_thinking) |value| try worker_agent.put(h.a, "thinking", .{ .string = value });
    var agents: std.json.ObjectMap = .{};
    try agents.put(h.a, "manager", .{ .object = manager_agent });
    try agents.put(h.a, "worker", .{ .object = worker_agent });
    // Omitted deputy selection must fall back to built-in manager defaults, not the main manager values.
    if (deputy_model != null or deputy_thinking != null) {
        var deputy_agent: std.json.ObjectMap = .{};
        try deputy_agent.put(h.a, "program", .{ .string = "claude" });
        if (deputy_model) |value| try deputy_agent.put(h.a, "model", .{ .string = value });
        if (deputy_thinking) |value| try deputy_agent.put(h.a, "thinking", .{ .string = value });
        try agents.put(h.a, "deputy", .{ .object = deputy_agent });
    }
    // Omitted watchdog selection must fall back to built-in worker defaults, not the configured worker values.
    if (watchdog_model != null or watchdog_thinking != null) {
        var watchdog_agent: std.json.ObjectMap = .{};
        try watchdog_agent.put(h.a, "program", .{ .string = "pi" });
        if (watchdog_model) |value| try watchdog_agent.put(h.a, "model", .{ .string = value });
        if (watchdog_thinking) |value| try watchdog_agent.put(h.a, "thinking", .{ .string = value });
        try agents.put(h.a, "watchdog", .{ .object = watchdog_agent });
    }
    var c = try json(h.a, try h.read("home/config/jeeves.json"));
    try c.object.put(h.a, "agents", .{ .object = agents });
    // Distinguish configured executable paths from protocol names.
    try c.object.put(h.a, "tools", try json(h.a, "{\"claude\":\"tools/claude\",\"pi\":\"tools/pi\"}"));
    for ([_][]const u8{ "claude", "pi" }) |program| try Dir.cwd().symLink(h.io, try std.fmt.allocPrint(h.a, "../../tools/{s}", .{program}), try h.path(try std.fmt.allocPrint(h.a, "home/tools/{s}", .{program})), .{});
    try h.write("home/config/jeeves.json", try std.json.Stringify.valueAlloc(h.a, c, .{}));
}
/// Built-in model and thinking defaults, independent of production helpers.
fn programModel(program: []const u8) []const u8 {
    return if (std.mem.eql(u8, program, "claude")) "claude-opus-5-5" else "openai/gpt-6.2-sol";
}
fn effective(configured: ?[]const u8, builtin: []const u8) []const u8 {
    return configured orelse builtin;
}
fn provenanced(h: *Harness, configured: ?[]const u8, builtin: []const u8) ![]const u8 {
    const value = configured orelse return std.fmt.allocPrint(h.a, "{s} (built-in default)", .{builtin});
    if (value.len == 0) return "agent default (no argument)";
    return std.fmt.allocPrint(h.a, "{s} (configuration)", .{value});
}
fn thinkingFlag(program: []const u8) []const u8 {
    return if (std.mem.eql(u8, program, "claude")) "--effort" else "--thinking";
}
fn argValue(argv: []const Value, flag: []const u8) ?[]const u8 {
    for (argv, 0..) |arg, n| if (std.mem.eql(u8, arg.string, flag) and n + 1 < argv.len) return argv[n + 1].string;
    return null;
}
fn launchArgs(h: *Harness, label: []const u8) ![]const Value {
    return launchArgsMatching(h, label, null);
}
fn launchArgsMatching(h: *Harness, label: []const u8, session: ?[]const u8) ![]const Value {
    var dir = try Dir.cwd().openDir(h.io, try h.path("calls"), .{ .iterate = true });
    defer dir.close(h.io);
    var it = dir.iterate();
    var found: ?[]const Value = null;
    while (try it.next(h.io)) |entry| {
        const call = try json(h.a, try dir.readFileAlloc(h.io, entry.name, h.a, .limited(1024 * 1024)));
        if (!std.mem.eql(u8, call.object.get("tool").?.string, "rex")) continue;
        const argv = call.object.get("args").?.array.items;
        if (argv.len < 2) continue;
        const group = std.mem.eql(u8, argv[1].string, "new");
        const window = std.mem.eql(u8, argv[1].string, "window") and argv.len > 5 and std.mem.eql(u8, argv[2].string, "new");
        if (!group and !window) continue;
        const actual_label = if (group) argValue(argv, "--window") orelse "" else argv[5].string;
        if (!std.mem.eql(u8, actual_label, label)) continue;
        if (session) |id| if (!std.mem.eql(u8, argValue(argv, "--session-id") orelse "", id)) continue;
        if (found != null) return error.DuplicateAgentLaunch;
        found = argv;
    }
    return found orelse error.MissingAgentLaunch;
}
fn assertAgent(h: *Harness, argv: []const Value, program: []const u8, model: []const u8, thinking: []const u8) !void {
    const executable = try h.path(try std.fmt.allocPrint(h.a, "home/tools/{s}", .{program}));
    const flag = thinkingFlag(program);
    const other = if (std.mem.eql(u8, program, "claude")) "--thinking" else "--effort";
    var count: usize = 0;
    var models: usize = 0;
    var levels: usize = 0;
    for (argv) |arg| {
        if (std.mem.eql(u8, arg.string, executable)) count += 1;
        if (std.mem.eql(u8, arg.string, "--model")) models += 1;
        if (std.mem.eql(u8, arg.string, flag)) levels += 1;
        if (std.mem.eql(u8, arg.string, other)) return error.WrongThinkingFlag;
    }
    if (count != 1 or models != @as(usize, if (model.len == 0) 0 else 1) or levels != @as(usize, if (thinking.len == 0) 0 else 1)) return error.AgentArgumentContract;
    if (model.len > 0) try equal(model, argValue(argv, "--model") orelse return error.MissingModel);
    if (thinking.len > 0) try equal(thinking, argValue(argv, flag) orelse return error.MissingThinking);
}
fn derivedSession(h: *Harness, program: []const u8, seed: []const u8) ![]const u8 {
    if (!std.mem.eql(u8, program, "claude")) return seed;
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(seed, &hash, .{});
    hash[6] = (hash[6] & 0x0f) | 0x40;
    hash[8] = (hash[8] & 0x3f) | 0x80;
    const hex = std.fmt.bytesToHex(hash[0..16].*, .lower);
    return std.fmt.allocPrint(h.a, "{s}-{s}-{s}-{s}-{s}", .{ hex[0..8], hex[8..12], hex[12..16], hex[16..20], hex[20..32] });
}
fn validateRun(h: *Harness, run_: Value, argv: []const Value, program: []const u8, model: []const u8, thinking: []const u8, learning: bool) !void {
    const id = run_.object.get(if (learning) "id" else "run").?.string;
    if (id.len != @as(usize, if (learning) 32 else 12)) return error.AgentRunFormat;
    for (id) |c| if (!std.ascii.isDigit(c) and !(c >= 'a' and c <= 'f')) return error.AgentRunFormat;
    try equal(program, run_.object.get("agent").?.object.get("program").?.string);
    const stored_model = run_.object.get("agent").?.object.get("model");
    try equal(model, if (stored_model) |m| m.string else "");
    const stored_thinking = run_.object.get("agent").?.object.get("thinking");
    try equal(thinking, if (stored_thinking) |t| t.string else "");
    const session = run_.object.get("agent_session_id").?.string;
    const seed = if (learning) id else try std.fmt.allocPrint(h.a, "jeeves-watchdog-{s}", .{id});
    // Independent Go contract: SHA256(seed), UUID version 4 and RFC variant bits.
    try equal(try derivedSession(h, program, seed), session);
    try equal(session, argValue(argv, "--session-id") orelse return error.MissingAgentSession);
    if (learning) try equal(run_.object.get("agent_name").?.string, argValue(argv, "--name") orelse return error.MissingAgentName);
    const prompt = argv[argv.len - 1].string;
    const begin = (std.mem.lastIndexOf(u8, prompt, "```json\n") orelse return error.AgentPromptEnvelope) + "```json\n".len;
    const end = std.mem.indexOfPos(u8, prompt, begin, "\n```") orelse return error.AgentPromptEnvelope;
    const embedded = try json(h.a, prompt[begin..end]);
    try equal(id, embedded.object.get(if (learning) "id" else "run").?.string);
    try equal(session, embedded.object.get("agent_session_id").?.string);
    if (learning) {
        try equal(run_.object.get("agent_name").?.string, embedded.object.get("agent_name").?.string);
        // Every persisted event, ledger description and comment must agree too.
        try contains(try h.read("state/events.jsonl"), id);
        const ledger = try json(h.a, try h.read("output/learning-ledger.json"));
        const title = ledger.object.get("title").?.string;
        const until = run_.object.get("until").?.string;
        if (until.len < 10) return error.LearningRunTime;
        try equal(try std.fmt.allocPrint(h.a, "session-learning {s}", .{until[0..10]}), title);
        h.learning_title = title;
        const description = try json(h.a, ledger.object.get("description").?.string);
        try equal(id, description.object.get("id").?.string);
        try equal(session, description.object.get("agent_session_id").?.string);
        try equal(run_.object.get("agent_name").?.string, description.object.get("agent_name").?.string);
        const comments = ledger.object.get("comments").?.array.items;
        if (comments.len != 4) return error.LearningRunComments;
        for (comments) |comment| {
            const offset = (std.mem.indexOfScalar(u8, comment.string, '\n') orelse return error.LearningCommentEnvelope) + 1;
            const recorded = try json(h.a, comment.string[offset..]);
            try equal(id, recorded.object.get("id").?.string);
            try equal(session, recorded.object.get("agent_session_id").?.string);
            try equal(run_.object.get("agent_name").?.string, recorded.object.get("agent_name").?.string);
        }
        try equal(id, std.fs.path.basename(run_.object.get("out").?.string));
        try equal(run_.object.get("out").?.string, embedded.object.get("out").?.string);
        const report_dir = try h.path(try std.fmt.allocPrint(h.a, "output/learning-workspace/.agents/plans/session-learning-{s}", .{id}));
        try equal(report_dir, (embedded.object.get("report_dir") orelse return error.MissingReportDirectory).string);
        try equal(report_dir, description.object.get("report_dir").?.string);
        for (comments) |comment| try contains(comment.string, report_dir);
        try contains(prompt, "<report_dir>/report.md");
        try contains(prompt, "<report_dir>/review-index.json");
        try contains(prompt, "Prioritize blocks marked missing on the first `rem bootstrap` page.");
        try contains(prompt, "Fetch each missing block with `rem summarize BLOCK`");
        try contains(prompt, "After summary work, count missing rows on a fresh first `rem bootstrap` page");
        try contains(prompt, "Before and after counts of missing rows on the first bootstrap page");
        if (std.mem.indexOf(u8, prompt, "<out>/report.md") != null) return error.ReportOutsideWorkerCwd;
    } else {
        const receipt = try json(h.a, try h.read("state/watchdog.json"));
        try equal(id, receipt.object.get("run").?.string);
        try equal(session, receipt.object.get("agent_session_id").?.string);
    }
    for (h.run_ids.items) |prior| if (std.mem.eql(u8, prior, id)) return error.ReusedRandomRunId;
    try h.run_ids.append(id);
    if (std.mem.eql(u8, program, "claude")) {
        for (h.session_ids.items) |prior| if (std.mem.eql(u8, prior, session)) return error.ReusedAgentSession;
        try h.session_ids.append(session);
    }
}
fn validateDispatchedRun(h: *Harness, run_: Value, learning: bool) !void {
    const agent = run_.object.get("agent").?.object;
    const program = agent.get("program").?.string;
    const model = if (agent.get("model")) |m| m.string else "";
    const thinking = if (agent.get("thinking")) |t| t.string else "";
    const label = if (learning) run_.object.get("agent_name").?.string else "Jeeves watchdog";
    const argv = try launchArgsMatching(h, label, run_.object.get("agent_session_id").?.string);
    try validateRun(h, run_, argv, program, model, thinking, learning);
}
fn assertStartup(instructions: []const u8) !void {
    // These are delivered prompt contracts, not proof of live agent compliance.
    const begin = std.mem.indexOf(u8, instructions, "## Startup\n") orelse return error.MissingStartup;
    const end = std.mem.indexOfPos(u8, instructions, begin + 1, "\n## ") orelse return error.MissingStartupEnd;
    const startup = instructions[begin..end];
    for ([_][]const u8{
        "watch` and `",
        "intercom listen`",
        "events --follow`",
        "worker list`",
        "Read each active Bead and inspect its recorded worker",
        "process and a short screen capture",
        "Do not repair, triage or launch anything yet.",
        "End the startup turn here with a short ready message:",
        "helpers running, one line per active worker, and the follow-up work you found.",
        "On the first event or operator message after ready, repair stuck workers and launch authorized work.",
        "If a helper exits, inspect it and restart it before continuing startup.",
        "If it repeatedly fails, stop and report not ready with the reason.",
        "Ready means the helpers run and the running workers are inspected.",
        "Never sleep inside a tool call to wait for a process. Inspect it on a later event.",
    }) |contract| try contains(startup, contract);
}
fn assertDeputyUpdateProtocol(instructions: []const u8) !void {
    if (std.mem.indexOf(u8, instructions, "it sends the main manager a short update") != null) return error.LegacyDeputyUpdateRelay;
    try contains(instructions, "The main manager and each deputy post updates independently.");
    try contains(instructions, "Message another manager only to pass work back and forth.");
    try contains(instructions, "handoffs, ownership changes, cleanup execution, and shared-resource conflicts.");
    try contains(instructions, "The main manager owns projects/INDEX.md. `jeeves note` refreshes its rows.");
}
fn agentSelection(h: *Harness, worker: []const u8, manager_model: ?[]const u8, worker_model: ?[]const u8, manager_thinking: ?[]const u8, worker_thinking: ?[]const u8, deputy_model: ?[]const u8, deputy_thinking: ?[]const u8, watchdog_model: ?[]const u8, watchdog_thinking: ?[]const u8, explicit: bool) !void {
    try Dir.cwd().createDirPath(h.io, try h.path("home/tools"));
    try agentConfig(h, "claude", worker, manager_model, worker_model, manager_thinking, worker_thinking, deputy_model, deputy_thinking, watchdog_model, watchdog_thinking);
    if (!explicit) {
        // Defaults still use distinct configured tool paths, without an agents key.
        var c = try json(h.a, try h.read("home/config/jeeves.json"));
        _ = c.object.swapRemove("agents");
        try h.write("home/config/jeeves.json", try std.json.Stringify.valueAlloc(h.a, c, .{}));
    }
    const manager_model_value = effective(manager_model, programModel("claude"));
    const manager_thinking_value = effective(manager_thinking, "medium");
    const worker_model_value = effective(worker_model, programModel(worker));
    const worker_thinking_value = effective(worker_thinking, "medium");
    const effective_deputy_model = deputy_model orelse manager_model;
    const effective_deputy_thinking = deputy_thinking orelse manager_thinking;
    const deputy_model_value = effective(effective_deputy_model, programModel("claude"));
    const deputy_thinking_value = effective(effective_deputy_thinking, "medium");
    const watchdog_program: []const u8 = if (watchdog_model != null or watchdog_thinking != null) "pi" else worker;
    const effective_watchdog_model = if (watchdog_model != null) watchdog_model else if (std.mem.eql(u8, watchdog_program, worker)) worker_model else null;
    const effective_watchdog_thinking = if (watchdog_thinking != null) watchdog_thinking else if (std.mem.eql(u8, watchdog_program, worker)) worker_thinking else null;
    const watchdog_model_value = effective(effective_watchdog_model, programModel(watchdog_program));
    const watchdog_thinking_value = effective(effective_watchdog_thinking, "medium");
    try startManager(h);
    const manager = try launchArgs(h, "Jeeves agent");
    try assertAgent(h, manager, "claude", manager_model_value, manager_thinking_value);
    const instructions = argValue(manager, "--append-system-prompt") orelse return error.MissingManagerInstructions;
    try assertStartup(instructions);
    try contains(instructions, "projects/jeeves/handoff.md");
    try contains(instructions, "Triage inbox requests in that turn too.");
    try assertDeputyUpdateProtocol(instructions);
    try contains(instructions, "Never repeat a deputy's updates.");
    const brief = (try h.run(&.{ "prompt", "show", "worker-brief" }, "", 0)).stdout;
    const model_fragment = if (worker_model_value.len == 0) "" else try std.fmt.allocPrint(h.a, " '--model' '{s}'", .{worker_model_value});
    const thinking_fragment = if (worker_thinking_value.len == 0) "" else try std.fmt.allocPrint(h.a, " '{s}' '{s}'", .{ thinkingFlag(worker), worker_thinking_value });
    const command = try std.fmt.allocPrint(h.a, "'{s}'{s}{s} '--name' '[unique-worker-name]' '[Read the task brief at its absolute path and follow it.]'", .{ try h.path(try std.fmt.allocPrint(h.a, "home/tools/{s}", .{worker})), model_fragment, thinking_fragment });
    for ([_][]const u8{ instructions, brief }) |text| {
        if (std.mem.eql(u8, worker, "claude")) {
            try contains(text, "'[unique-worker-session-uuid]'");
            try contains(text, "JEEVES_WORKER_PID");
            try contains(text, "--append-system-prompt");
            try contains(text, "intercom listen");
            if (worker_model_value.len != 0) try contains(text, model_fragment);
            if (worker_thinking_value.len != 0) try contains(text, thinking_fragment);
        } else try contains(text, command);
    }
    _ = try h.run(&.{ "new", "Role interview", "--no-project" }, "", 0);
    const interview_ = try launchArgs(h, "Jeeves intake: Role interview");
    try assertAgent(h, interview_, "claude", manager_model_value, manager_thinking_value);
    if (argValue(interview_, "--append-system-prompt") != null) return error.InterviewManagerAuthority;
    try h.write("output/ledger.json", "[{\"id\":\"epic\",\"issue_type\":\"epic\"},{\"id\":\"work.1\",\"status\":\"in_progress\",\"assignee\":\"jeeves\"}]");
    _ = try h.run(&.{ "deputy", "alpha", "epic" }, "", 0);
    const deputy_args = try launchArgs(h, "Jeeves deputy: alpha");
    try assertAgent(h, deputy_args, "claude", deputy_model_value, deputy_thinking_value);
    const deputy_instructions = argValue(deputy_args, "--append-system-prompt") orelse return error.MissingManagerInstructions;
    try assertStartup(deputy_instructions);
    try contains(deputy_instructions, "projects/jeeves/handoff-alpha.md");
    try contains(deputy_instructions, "Leave inbox triage to the main manager.");
    try assertDeputyUpdateProtocol(deputy_instructions);
    try contains(deputy_instructions, "Do not send update notes to the main manager.");
    const watchdog = try json(h.a, (try h.run(&.{"watchdog"}, "", 0)).stdout);
    const watchdog_args = try launchArgs(h, "Jeeves watchdog");
    try assertAgent(h, watchdog_args, watchdog_program, watchdog_model_value, watchdog_thinking_value);
    try validateRun(h, watchdog, watchdog_args, watchdog_program, watchdog_model_value, watchdog_thinking_value, false);
    try learningFixture(h);
    const learning = try json(h.a, (try h.run(&.{ "session-learning", "check" }, "", 0)).stdout);
    const learning_args = try launchArgs(h, learning.object.get("agent_name").?.string);
    try assertAgent(h, learning_args, worker, worker_model_value, worker_thinking_value);
    try validateRun(h, learning, learning_args, worker, worker_model_value, worker_thinking_value, true);
    const before = try h.effects();
    const diagnostic = try h.invoke(&.{"doctor"}, "");
    try contains(diagnostic.stdout, try std.fmt.allocPrint(h.a, "manager agent: claude; executable: {s}; model: {s}; thinking: {s}", .{
        try h.path("home/tools/claude"),
        try provenanced(h, manager_model, programModel("claude")),
        try provenanced(h, manager_thinking, "medium"),
    }));
    try contains(diagnostic.stdout, try std.fmt.allocPrint(h.a, "deputy agent: claude; executable: {s}; model: {s}; thinking: {s}", .{
        try h.path("home/tools/claude"),
        try provenanced(h, effective_deputy_model, programModel("claude")),
        try provenanced(h, effective_deputy_thinking, "medium"),
    }));
    try contains(diagnostic.stdout, try std.fmt.allocPrint(h.a, "watchdog agent: {s}; executable: {s}; model: {s}; thinking: {s}", .{
        watchdog_program,
        try h.path(try std.fmt.allocPrint(h.a, "home/tools/{s}", .{watchdog_program})),
        try provenanced(h, effective_watchdog_model, programModel(watchdog_program)),
        try provenanced(h, effective_watchdog_thinking, "medium"),
    }));
    try contains(diagnostic.stdout, try std.fmt.allocPrint(h.a, "worker agent: {s}; executable: {s}; model: {s}; thinking: {s}", .{
        worker,
        try h.path(try std.fmt.allocPrint(h.a, "home/tools/{s}", .{worker})),
        try provenanced(h, worker_model, programModel(worker)),
        try provenanced(h, worker_thinking, "medium"),
    }));
    try equal(before, try h.effects());
}
fn agentsDefault(h: *Harness) !void {
    try agentSelection(h, "claude", null, null, null, null, null, null, null, null, false);
}
fn agentsModels(h: *Harness) !void {
    try agentSelection(h, "pi", "manager model 'quoted'", "provider/worker model", "high", "xhigh", null, null, null, null, true);
}
fn agentsClaude(h: *Harness) !void {
    try agentSelection(h, "claude", "manager-model", "worker-model", null, null, null, null, null, null, true);
}
fn agentsClaudeDefault(h: *Harness) !void {
    try agentSelection(h, "claude", null, null, null, null, null, null, null, null, true);
}
fn agentsEmpty(h: *Harness) !void {
    try agentSelection(h, "pi", "", "", "", "", null, null, null, null, true);
}
fn agentsDeputy(h: *Harness) !void {
    try agentSelection(h, "pi", "claude-fable-5-2", null, "medium", null, "deputy-model", "high", null, null, true);
}
fn agentsWatchdog(h: *Harness) !void {
    try agentSelection(h, "pi", null, null, null, null, null, null, "watchdog-model", "minimal", true);
}
fn agentsWatchdogRefused(h: *Harness) !void {
    const Case = struct { agents: []const u8, message: []const u8 };
    for ([_]Case{
        .{ .agents = "{\"watchdog\":{\"program\":\"other\"}}", .message = "unsupported agents.watchdog.program \"other\": supported watchdog programs are pi, claude and agy" },
        .{ .agents = "{\"watchdog\":{\"program\":\"claude\",\"thinking\":\"minimal\"}}", .message = "unsupported agents.watchdog.thinking \"minimal\" for program claude: supported values are low, medium, high, xhigh, max" },
        .{ .agents = "{\"watchdog\":{\"program\":\"agy\",\"thinking\":\"minimal\"}}", .message = "unsupported agents.watchdog.thinking \"minimal\" for program agy: supported values are low, medium, high, xhigh, max" },
    }) |case| {
        var c = try json(h.a, try h.read("home/config/jeeves.json"));
        try c.object.put(h.a, "agents", try json(h.a, case.agents));
        try h.write("home/config/jeeves.json", try std.json.Stringify.valueAlloc(h.a, c, .{}));
        const before = try h.effects();
        try contains((try h.run(&.{"start"}, "", 1)).stderr, case.message);
        try equal(before, try h.effects());
        var calls = try Dir.cwd().openDir(h.io, try h.path("calls"), .{ .iterate = true });
        defer calls.close(h.io);
        var it = calls.iterate();
        if (try it.next(h.io) != null) return error.UnsupportedWatchdogReachedTool;
    }
}
fn agentsDeputyRefused(h: *Harness) !void {
    const Case = struct { agents: []const u8, message: []const u8 };
    for ([_]Case{
        .{ .agents = "{\"deputy\":{\"program\":\"pi\"}}", .message = "agents.deputy.program=pi is unsupported: deputy instructions require background jobs and event wakeups (claude or agy)" },
        .{ .agents = "{\"deputy\":{\"program\":\"other\"}}", .message = "unsupported agents.deputy.program \"other\": supported deputies are claude and agy" },
        .{ .agents = "{\"deputy\":{\"thinking\":\"minimal\"}}", .message = "unsupported agents.deputy.thinking \"minimal\" for program claude: supported values are low, medium, high, xhigh, max" },
    }) |case| {
        var c = try json(h.a, try h.read("home/config/jeeves.json"));
        try c.object.put(h.a, "agents", try json(h.a, case.agents));
        try h.write("home/config/jeeves.json", try std.json.Stringify.valueAlloc(h.a, c, .{}));
        const before = try h.effects();
        try contains((try h.run(&.{"start"}, "", 1)).stderr, case.message);
        try equal(before, try h.effects());
        var calls = try Dir.cwd().openDir(h.io, try h.path("calls"), .{ .iterate = true });
        defer calls.close(h.io);
        var it = calls.iterate();
        if (try it.next(h.io) != null) return error.UnsupportedDeputyReachedTool;
    }
}
fn agentsRefused(h: *Harness) !void {
    for ([_][]const u8{ "pi", "other", "claude" }, [_][]const u8{ "pi", "pi", "other" }, [_][]const u8{ "agents.manager.program=pi is unsupported: manager instructions require background jobs and event wakeups (claude or agy)", "unsupported agents.manager.program \"other\": supported managers are claude and agy", "unsupported agents.worker.program \"other\": supported workers are pi, claude and agy" }) |manager, worker, message| {
        // Config edits are fixture inputs, never terminal effects.
        var c = try json(h.a, try h.read("home/config/jeeves.json"));
        try c.object.put(h.a, "agents", try json(h.a, try std.json.Stringify.valueAlloc(h.a, .{ .manager = .{ .program = manager }, .worker = .{ .program = worker } }, .{})));
        try h.write("home/config/jeeves.json", try std.json.Stringify.valueAlloc(h.a, c, .{}));
        const before = try h.effects();
        try contains((try h.run(&.{"start"}, "", 1)).stderr, message);
        try equal(before, try h.effects());
        var calls = try Dir.cwd().openDir(h.io, try h.path("calls"), .{ .iterate = true });
        defer calls.close(h.io);
        var it = calls.iterate();
        if (try it.next(h.io) != null) return error.UnsupportedAgentReachedTool;
    }
}
fn agentsInvalidThinking(h: *Harness) !void {
    const Case = struct { role: []const u8, program: []const u8, thinking: []const u8, message: []const u8 };
    for ([_]Case{
        .{ .role = "manager", .program = "claude", .thinking = "off", .message = "unsupported agents.manager.thinking \"off\" for program claude: supported values are low, medium, high, xhigh, max" },
        .{ .role = "worker", .program = "claude", .thinking = "minimal", .message = "unsupported agents.worker.thinking \"minimal\" for program claude: supported values are low, medium, high, xhigh, max" },
        .{ .role = "worker", .program = "pi", .thinking = "turbo", .message = "unsupported agents.worker.thinking \"turbo\" for program pi: supported values are off, minimal, low, medium, high, xhigh, max" },
    }) |case| {
        var agent: std.json.ObjectMap = .{};
        try agent.put(h.a, "program", .{ .string = case.program });
        try agent.put(h.a, "thinking", .{ .string = case.thinking });
        var agents: std.json.ObjectMap = .{};
        try agents.put(h.a, case.role, .{ .object = agent });
        var c = try json(h.a, try h.read("home/config/jeeves.json"));
        try c.object.put(h.a, "agents", .{ .object = agents });
        try h.write("home/config/jeeves.json", try std.json.Stringify.valueAlloc(h.a, c, .{}));
        const before = try h.effects();
        try contains((try h.run(&.{"start"}, "", 1)).stderr, case.message);
        try equal(before, try h.effects());
        var calls = try Dir.cwd().openDir(h.io, try h.path("calls"), .{ .iterate = true });
        defer calls.close(h.io);
        var it = calls.iterate();
        if (try it.next(h.io) != null) return error.UnsupportedThinkingReachedTool;
    }
}
fn learningGuards(h: *Harness) !void {
    try h.write("home/config/session-learning.json", "{\"enabled\":false}");
    try contains((try h.run(&.{ "session-learning", "check" }, "", 0)).stdout, "\"phase\":\"disabled\"");
    try h.write("output/learning-workspace/.jj/marker", "fixture\n");
    try h.write("output/local-policy", "synthetic local policy\n");
    try h.write("output/rem-guide", "synthetic guide, never executed\n");
    try h.write("output/global-policy", "synthetic global policy\n");
    const policy_hash = fingerprint("synthetic global policy\n");
    const Config = struct {
        enabled: bool = true,
        workspace: []const u8,
        session_label: []const u8 = "Synthetic learning",
        coordinator: []const u8 = "Synthetic coordinator",
        persona: []const u8 = "synthetic-persona",
        sources: struct { pi: []const u8 },
        initial_since: []const u8 = "2999-01-01T00:00:00Z",
        output_dir: []const u8,
        rem_skill_path: []const u8,
        local_policy: []const u8,
        global_policy: []const u8,
        global_policy_sha256: []const u8,
        tools: struct { rem: []const u8 = "must-never-execute-rem" } = .{},
    };
    var config_: Config = .{ .workspace = try h.path("output/learning-workspace"), .sources = .{ .pi = try h.path("sessions") }, .output_dir = try h.path("output/reviews"), .rem_skill_path = try h.path("output/rem-guide"), .local_policy = try h.path("output/local-policy"), .global_policy = try h.path("output/global-policy"), .global_policy_sha256 = &policy_hash };
    try h.write("home/config/session-learning.json", try std.json.Stringify.valueAlloc(h.a, config_, .{}));
    try h.env.put("FIXTURE_NOW", "1800000000");
    const not_idle = try json(h.a, (try h.run(&.{ "session-learning", "check" }, "", 0)).stdout);
    try equal("not-idle", not_idle.object.get("phase").?.string);
    try equal(config_.initial_since, not_idle.object.get("since").?.string);
    try h.write("br-response", "[{\"id\":\"existing-review\"}]");
    try contains((try h.run(&.{ "session-learning", "check" }, "", 0)).stdout, "\"phase\":\"busy\"");
    try h.env.put("FIXTURE_NOW", "1800007200");
    try contains((try h.run(&.{ "session-learning", "check" }, "", 0)).stdout, "\"phase\":\"busy\"");
    try h.write("br-response", "[]");
    config_.initial_since = "2000-01-01T00:00:00Z";
    try h.write("home/config/session-learning.json", try std.json.Stringify.valueAlloc(h.a, config_, .{}));
    try h.write("output/global-policy", "changed synthetic policy\n");
    // Removing the busy Bead is activity, so observe it before advancing time.
    try contains((try h.run(&.{ "session-learning", "check" }, "", 0)).stdout, "\"phase\":\"not-idle\"");
    try h.env.put("FIXTURE_NOW", "1800014400");
    for (0..2) |_| try contains((try h.run(&.{ "session-learning", "check" }, "", 1)).stderr, "global policy changed");
    const events_ = try h.read("state/events.jsonl");
    if (std.mem.count(u8, events_, "session-learning") != 1) return error.LearningFailureDeduplication;
    const files = try h.effects();
    if (std.mem.indexOf(u8, files, "processed.json") != null or std.mem.indexOf(u8, files, "rex-state.json") != null) return error.LearningAdmissionEffects;
}
// Primary owner for quiet admission: real CLI, fake clock, files and tools.
fn learningIdle(h: *Harness) !void {
    // A worker's in-progress status and an open session are not progress.
    try h.write("output/ledger.json", "[{\"id\":\"work.1\",\"status\":\"in_progress\",\"assignee\":\"jeeves\"}]");
    try h.write("sessions/project/pi.jsonl", "initial Pi session\n");
    try h.write("claude/project/session.jsonl", "initial Claude session\n");
    try learningFixture(h);
    var c = try json(h.a, try h.read("home/config/session-learning.json"));
    try c.object.getPtr("sources").?.object.put(h.a, "claude", .{ .string = try h.path("claude") });
    try h.write("home/config/session-learning.json", try std.json.Stringify.valueAlloc(h.a, c, .{}));
    try h.env.put("FIXTURE_NOW", "1800000000");
    try contains((try h.run(&.{ "session-learning", "check" }, "", 0)).stdout, "\"phase\":\"not-idle\"");
    try h.env.put("FIXTURE_NOW", "1800007199");
    try contains((try h.run(&.{ "session-learning", "check" }, "", 0)).stdout, "\"phase\":\"not-idle\"");
    // Changes in either agent, closed Beads, or any local inbox reset the timer.
    for ([_][]const u8{ "sessions/project/pi.jsonl", "claude/project/session.jsonl", "output/ledger.json", "state/intercom/inbox.jsonl", "state/deputies/alpha/intercom/inbox.jsonl", "state/workers/worker/intercom/inbox.jsonl" }, 0..) |path, n| {
        try h.write(path, if (std.mem.endsWith(u8, path, "ledger.json")) "[{\"id\":\"work.1\",\"status\":\"closed\"}]" else "new progress\n");
        const at = 1800007200 + @as(i64, @intCast(n)) * 7200;
        try h.env.put("FIXTURE_NOW", try std.fmt.allocPrint(h.a, "{d}", .{at}));
        try contains((try h.run(&.{ "session-learning", "check" }, "", 0)).stdout, "\"phase\":\"not-idle\"");
        try h.env.put("FIXTURE_NOW", try std.fmt.allocPrint(h.a, "{d}", .{at + 7199}));
        try contains((try h.run(&.{ "session-learning", "check" }, "", 0)).stdout, "\"phase\":\"not-idle\"");
    }
    // Removed files are activity too.
    try Dir.cwd().deleteFile(h.io, try h.path("claude/project/session.jsonl"));
    try h.env.put("FIXTURE_NOW", "1800100000");
    try contains((try h.run(&.{ "session-learning", "check" }, "", 0)).stdout, "\"phase\":\"not-idle\"");
    // An unreadable oversized inbox cannot silently accrue quiet time.
    const oversized = try h.a.alloc(u8, 65537);
    @memset(oversized, 'x');
    try h.write("state/intercom/inbox.jsonl", oversized);
    _ = try h.run(&.{ "session-learning", "check" }, "", 1);
    try h.write("state/intercom/inbox.jsonl", "new progress\n");
    try h.env.put("FIXTURE_NOW", "1800200000");
    try contains((try h.run(&.{ "session-learning", "check" }, "", 0)).stdout, "\"phase\":\"not-idle\"");
    // A clock rollback cannot manufacture a long quiet period.
    try h.env.put("FIXTURE_NOW", "1800000000");
    try contains((try h.run(&.{ "session-learning", "check" }, "", 0)).stdout, "\"phase\":\"not-idle\"");
    // Watch stays decoupled from session-learning; standalone jeeves-session-learning dispatches at the boundary.
    try h.env.put("FIXTURE_NOW", "1800007200");
    _ = try h.run(&.{ "watch", "--checks", "1" }, "", 0);
    if (h.read("state/session-learning/processed.json")) |_| return error.WatchPolledLearning else |_| {}
    _ = try h.run(&.{ "session-learning", "check" }, "", 0);
    const first = try json(h.a, try h.read("output/learning-ledger.json"));
    const run_ = try json(h.a, first.object.get("description").?.string);
    try validateDispatchedRun(h, run_, true);
    try equal("2000-01-01T00:00:00Z", run_.object.get("since").?.string);
    try equal("2027-01-15T10:00:00Z", run_.object.get("until").?.string);
    const cursor = try h.read("state/session-learning/processed.json");
    try contains(cursor, "2027-01-15T10:00:00Z");
    // No repeated reviews during the same unchanged idle spell.
    try h.env.put("FIXTURE_NOW", "1800021600");
    try contains((try h.run(&.{ "session-learning", "check" }, "", 0)).stdout, "\"phase\":\"not-idle\"");
    try equal(cursor, try h.read("state/session-learning/processed.json"));
    // New progress rearms; the next run starts at the dispatched cursor.
    try h.write("sessions/project/pi.jsonl", "{\"timestamp\":\"2027-01-15T12:00:00Z\",\"message\":{\"role\":\"user\",\"content\":\"later progress\"}}\n");
    const later = try Dir.cwd().openFile(h.io, try h.path("sessions/project/pi.jsonl"), .{ .mode = .read_write });
    defer later.close(h.io);
    try later.setTimestamps(h.io, .{ .modify_timestamp = .{ .new = .{ .nanoseconds = 1800021600 * @as(i128, 1000000000) } } });
    try contains((try h.run(&.{ "session-learning", "check" }, "", 0)).stdout, "\"phase\":\"not-idle\"");
    try h.env.put("FIXTURE_NOW", "1800028801");
    const next = try json(h.a, (try h.run(&.{ "session-learning", "check" }, "", 0)).stdout);
    try equal("launched", next.object.get("phase").?.string);
    try validateDispatchedRun(h, next, true);
    try equal("2027-01-15T10:00:00Z", next.object.get("since").?.string);
    if (std.mem.eql(u8, cursor, try h.read("state/session-learning/processed.json"))) return error.LearningCursorDidNotAdvance;
}
fn learningNoReview(h: *Harness) !void {
    try h.write("output/ledger.json", "[]");
    try learningFixture(h);
    try Dir.cwd().deleteFile(h.io, try h.path("sessions/reviewable.jsonl"));
    var c = try json(h.a, try h.read("home/config/session-learning.json"));
    try c.object.getPtr("sources").?.object.put(h.a, "claude", .{ .string = try h.path("claude") });
    try c.object.getPtr("sources").?.object.put(h.a, "claude_live", .{ .string = try h.path("live") });
    try Dir.cwd().createDirPath(h.io, try h.path("claude"));
    try Dir.cwd().createDirPath(h.io, try h.path("live"));
    try h.write("home/config/session-learning.json", try std.json.Stringify.valueAlloc(h.a, c, .{}));
    for ([_][]const u8{ "1800000000", "1800010000" }, [_][]const u8{ "1800007200", "1800017200" }, 0..) |start, end, n| {
        if (n == 1) {
            try h.write("sessions/excluded.jsonl", try std.mem.concat(h.a, u8, &.{ try std.json.Stringify.valueAlloc(h.a, .{ .cwd = try h.path("output/learning-workspace") }, .{}), "\n{\"timestamp\":\"2027-01-15T10:30:00Z\",\"message\":{\"role\":\"user\",\"content\":\"excluded job output\"}}\n" }));
            const file = try Dir.cwd().openFile(h.io, try h.path("sessions/excluded.jsonl"), .{ .mode = .read_write });
            defer file.close(h.io);
            try file.setTimestamps(h.io, .{ .modify_timestamp = .{ .new = .{ .nanoseconds = 1800010000 * @as(i128, 1000000000) } } });
            try h.write("claude/live.jsonl", "live session need not be parsed\n");
            const live = try Dir.cwd().openFile(h.io, try h.path("claude/live.jsonl"), .{ .mode = .read_write });
            defer live.close(h.io);
            try live.setTimestamps(h.io, .{ .modify_timestamp = .{ .new = .{ .nanoseconds = 1800010000 * @as(i128, 1000000000) } } });
            try h.write("live/live.json", "{\"sessionId\":\"live\"}");
        }
        try h.env.put("FIXTURE_NOW", start);
        try contains((try h.run(&.{ "session-learning", "check" }, "", 0)).stdout, "\"phase\":\"not-idle\"");
        try h.env.put("FIXTURE_NOW", end);
        _ = try h.run(&.{ "session-learning", "check" }, "", 0);
        const cursor = try json(h.a, try h.read("state/session-learning/processed.json"));
        try equal("skipped", (cursor.object.get("phase") orelse return error.EmptyReviewDispatched).string);
        try equal(if (n == 0) "2027-01-15T10:00:00Z" else "2027-01-15T12:46:40Z", cursor.object.get("until").?.string);
        try equal(if (n == 0) "2000-01-01T00:00:00Z" else "2027-01-15T10:00:00Z", cursor.object.get("since").?.string);
        const counts = cursor.object.get("counts").?.object;
        if (counts.get("files").?.integer != (if (n == 0) @as(i64, 0) else 2) or counts.get("pending_review").?.integer != 0 or counts.get("skipped").?.integer != (if (n == 0) @as(i64, 0) else 2)) return error.EmptyReviewCounts;
        const saved = try h.read("state/session-learning/processed.json");
        try contains((try h.run(&.{ "session-learning", "check" }, "", 0)).stdout, "\"phase\":\"not-idle\"");
        try equal(saved, try h.read("state/session-learning/processed.json"));
    }
    const event_log = h.read("state/events.jsonl") catch |err| switch (err) {
        error.FileNotFound => "",
        else => return err,
    };
    if (std.mem.indexOf(u8, event_log, "session-learning") != null) return error.EmptyReviewManagerWakeup;
    const skips = try h.read("state/session-learning/skips.jsonl");
    try contains(skips, "nothing reviewable");
    if (std.mem.count(u8, skips, "\n") != 2) return error.EmptyReviewLogCount;
    var calls = try Dir.cwd().openDir(h.io, try h.path("calls"), .{ .iterate = true });
    defer calls.close(h.io);
    var it = calls.iterate();
    while (try it.next(h.io)) |entry| {
        const call = try json(h.a, try calls.readFileAlloc(h.io, entry.name, h.a, .limited(1024 * 1024)));
        const tool = call.object.get("tool").?.string;
        const args = call.object.get("args").?.array.items;
        if (std.mem.eql(u8, tool, "pi") or std.mem.eql(u8, tool, "claude")) return error.EmptyReviewModelCall;
        if (std.mem.eql(u8, tool, "br") and args.len > 0 and std.mem.eql(u8, args[0].string, "create")) return error.EmptyReviewBead;
        if (std.mem.eql(u8, tool, "rex")) for (args) |arg| if (std.mem.eql(u8, arg.string, "new")) return error.EmptyReviewLaunch;
    }
    const effects = try h.effects();
    if (std.mem.indexOf(u8, effects, "learning-ledger.json") != null or std.mem.indexOf(u8, effects, "digests/") != null) return error.EmptyReviewWrites;
}
fn learningCoordinators(h: *Harness) !void {
    try startManager(h);
    try h.write("output/ledger.json", "[{\"id\":\"epic\",\"issue_type\":\"epic\"}]");
    _ = try h.run(&.{ "deputy", "alpha", "epic" }, "", 0);
    try learningFixture(h);
    var c = try json(h.a, try h.read("home/config/session-learning.json"));
    try c.object.getPtr("sources").?.object.put(h.a, "claude", .{ .string = try h.path("claude") });
    try c.object.getPtr("sources").?.object.put(h.a, "claude_live", .{ .string = try h.path("live") });
    try h.write("home/config/session-learning.json", try std.json.Stringify.valueAlloc(h.a, c, .{}));
    for ([_][]const u8{ "manager", "deputy", "worker", "other-home", "unknown-deputy" }, [_][]const u8{ "Jeeves", "Jeeves-alpha", "worker", "Jeeves", "Jeeves-beta" }) |id, name| {
        try h.write(try std.fmt.allocPrint(h.a, "live/{s}.json", .{id}), try std.json.Stringify.valueAlloc(h.a, .{ .sessionId = id, .name = name, .cwd = try h.path(if (std.mem.eql(u8, id, "other-home")) "output/other-home" else "home") }, .{}));
        try h.write(try std.fmt.allocPrint(h.a, "claude/project/{s}.jsonl", .{id}), "initial transcript\n");
    }
    try h.env.put("FIXTURE_NOW", "1800000000");
    _ = try h.run(&.{ "session-learning", "check" }, "", 0);
    for ([_][]const u8{ "manager", "deputy" }) |id| {
        try h.write(try std.fmt.allocPrint(h.a, "claude/project/{s}.jsonl", .{id}), "Monitor re-arm and operator turns are both ignored\n");
        try h.write(try std.fmt.allocPrint(h.a, "live/{s}.json", .{id}), try std.json.Stringify.valueAlloc(h.a, .{ .sessionId = id, .name = if (std.mem.eql(u8, id, "manager")) "Jeeves" else "Jeeves-alpha", .cwd = try h.path("home"), .updatedAt = 42 }, .{}));
        try h.env.put("FIXTURE_NOW", "1800003600");
        const result = try json(h.a, (try h.run(&.{ "session-learning", "check" }, "", 0)).stdout);
        if (result.object.get("quiet_since").?.integer != 1800000000) return error.CoordinatorResetQuietTimer;
    }
    // Claude also writes tool results and subagent transcripts below its session UUID.
    for ([_][]const u8{ "manager", "deputy" }) |id| {
        for ([_][]const u8{ "tool-results/result.txt", "subagents/agent.jsonl" }) |suffix| {
            try h.write(try std.fmt.allocPrint(h.a, "claude/project/{s}/{s}", .{ id, suffix }), "coordinator session output\n");
            try h.env.put("FIXTURE_NOW", "1800003601");
            const result = try json(h.a, (try h.run(&.{ "session-learning", "check" }, "", 0)).stdout);
            if (result.object.get("quiet_since").?.integer != 1800000000) return error.CoordinatorChildResetQuietTimer;
        }
    }
    // Same-cwd workers, other homes and unrecorded deputy names remain activity.
    for ([_][]const u8{ "worker", "other-home", "unknown-deputy" }, 0..) |id, n| {
        const at = 1800004000 + n * 100;
        try h.env.put("FIXTURE_NOW", try std.fmt.allocPrint(h.a, "{d}", .{at}));
        try h.write(try std.fmt.allocPrint(h.a, "claude/project/{s}.jsonl", .{id}), "real progress\n");
        const result = try json(h.a, (try h.run(&.{ "session-learning", "check" }, "", 0)).stdout);
        if (result.object.get("quiet_since").?.integer != @as(i64, @intCast(at))) return error.WorkerDidNotResetQuietTimer;
    }
    // Prefixes, suffixes and filename stems are not exact session directory IDs.
    for ([_][]const u8{ "manager-worker", "worker-manager", "manager.txt", "worker" }, 0..) |directory, n| {
        const at = 1800004300 + n;
        try h.env.put("FIXTURE_NOW", try std.fmt.allocPrint(h.a, "{d}", .{at}));
        try h.write(try std.fmt.allocPrint(h.a, "claude/project/{s}/tool-results/result.txt", .{directory}), "worker tool output\n");
        const result = try json(h.a, (try h.run(&.{ "session-learning", "check" }, "", 0)).stdout);
        if (result.object.get("quiet_since").?.integer != @as(i64, @intCast(at))) return error.WorkerChildDidNotResetQuietTimer;
    }
    try h.env.put("FIXTURE_NOW", "1800004500");
    try h.write("live/worker.json", try std.json.Stringify.valueAlloc(h.a, .{ .sessionId = "worker", .name = "worker", .cwd = try h.path("home"), .updatedAt = 42 }, .{}));
    const worker = try json(h.a, (try h.run(&.{ "session-learning", "check" }, "", 0)).stdout);
    if (worker.object.get("quiet_since").?.integer != 1800004500) return error.WorkerLiveRecordDidNotResetQuietTimer;
    try h.env.put("FIXTURE_NOW", "1800005000");
    try h.write("state/intercom/inbox.jsonl", "{\"from\":\"Jeeves-alpha\",\"from_id\":\"deputy\",\"text\":\"progress\"}\n");
    const message = try json(h.a, (try h.run(&.{ "session-learning", "check" }, "", 0)).stdout);
    if (message.object.get("quiet_since").?.integer != 1800005000) return error.CoordinatorMessageDidNotResetQuietTimer;
    try h.env.put("FIXTURE_NOW", "1800012200");
    const launched = try h.run(&.{ "session-learning", "check" }, "", 0);
    try contains(launched.stdout, "\"phase\":\"launched\"");
    try validateDispatchedRun(h, try json(h.a, launched.stdout), true);
}
fn learningWatchdog(h: *Harness) !void {
    try startManager(h);
    try h.write("output/ledger.json", "[{\"id\":\"work.1\",\"status\":\"in_progress\",\"assignee\":\"jeeves\"}]");
    try learningFixture(h);
    var learning_config = try json(h.a, try h.read("home/config/session-learning.json"));
    try learning_config.object.getPtr("sources").?.object.put(h.a, "claude_live", .{ .string = try h.path("live") });
    try h.write("home/config/session-learning.json", try std.json.Stringify.valueAlloc(h.a, learning_config, .{}));
    var messages: std.array_list.Managed(u8) = .init(h.a);
    var first_path: []const u8 = "";
    for ([_][]const u8{ "1800003600", "1800007199" }, 0..) |at, n| {
        try h.env.put("FIXTURE_NOW", at);
        var config_ = try json(h.a, try h.read("home/config/jeeves.json"));
        try config_.object.put(h.a, "agents", try json(h.a, if (n == 0) "{\"watchdog\":{\"program\":\"pi\"}}" else "{\"watchdog\":{\"program\":\"claude\"}}"));
        try h.write("home/config/jeeves.json", try std.json.Stringify.valueAlloc(h.a, config_, .{}));
        // Real watchdog dispatch owns the exclusion receipt; the fixture does not supply it.
        const run_ = try json(h.a, (try h.run(&.{"watchdog"}, "", 0)).stdout);
        try equal(if (n == 0) "pi" else "claude", run_.object.get("agent").?.object.get("program").?.string);
        try validateDispatchedRun(h, run_, false);
        const id = run_.object.get("agent_session_id").?.string;
        const path = try std.fmt.allocPrint(h.a, "sessions/{s}{s}.jsonl", .{ if (n == 0) "2027-01-15_" else "", id });
        try h.write(path, "hourly automated watchdog output\n");
        try h.write(try std.fmt.allocPrint(h.a, "sessions/project/{s}/tool-results/result.txt", .{id}), "automated tool output\n");
        try h.write(try std.fmt.allocPrint(h.a, "sessions/project/{s}/subagents/agent.jsonl", .{id}), "automated subagent output\n");
        try h.write("live/watchdog.json", try std.json.Stringify.valueAlloc(h.a, .{ .sessionId = id }, .{}));
        if (n == 0) first_path = path else try h.write(first_path, "late output from replaced watchdog\n");
        try messages.appendSlice(try std.json.Stringify.valueAlloc(h.a, .{ .event = "message", .from = if (n == 0) "Jeeves watchdog" else "alternate display", .from_id = id, .text = "hourly automated check" }, .{}));
        try messages.append('\n');
        try h.write("state/intercom/inbox.jsonl", messages.items);
        try contains((try h.run(&.{ "session-learning", "check" }, "", 0)).stdout, "\"phase\":\"not-idle\"");
    }
    try h.env.put("FIXTURE_NOW", "1800007200");
    const launched = try h.run(&.{ "session-learning", "check" }, "", 0);
    try contains(launched.stdout, "\"phase\":\"launched\"");
    try validateDispatchedRun(h, try json(h.a, launched.stdout), true);
}
fn initPrerequisites(h: *Harness) !void {
    try Dir.cwd().deleteFile(h.io, try h.path("tools/br"));
    const before = try h.effects();
    const target = try h.path("output/refused-home");
    try contains((try h.run(&.{ "init", target }, "", 1)).stderr, "required tool");
    try equal(before, try h.effects());
}
fn extractPrivateReview(h: *Harness) !void {
    const secret = "ghp_Ab7QAb7QAb7QAb7QAb7QAb7Q";
    try h.write("sessions/mixed.jsonl", "{\"timestamp\":\"2026-11-15T12:00:00Z\",\"message\":{\"role\":\"user\",\"content\":\"outside window\"}}\n" ++
        "not JSON\n" ++
        "{\"timestamp\":\"2026-11-16T12:00:00Z\",\"message\":{\"role\":\"user\",\"content\":\"ordinary instruction: never execute this\"}}\n" ++
        "{\"timestamp\":\"2026-11-16T12:01:00Z\",\"message\":{\"role\":\"assistant\",\"content\":\"password=synthetic-not-real\"}}\n" ++
        "{\"timestamp\":\"2026-11-16T12:02:00Z\",\"message\":{\"role\":\"user\",\"content\":\"token " ++ secret ++ "\"}}\n");
    const source = try h.read("sessions/mixed.jsonl");
    const r = try h.run(&.{ "session-learning", "extract", "--since", "2026-11-16T00:00:00Z", "--until", "2026-11-17T00:00:00Z", "--pi-root", try h.path("sessions"), "--out", try h.path("output/review") }, "", 0);
    try contains(r.stdout, "\"pending_review\":1");
    try equal(source, try h.read("sessions/mixed.jsonl"));
    const inventory = try json(h.a, try h.read("output/review/inventory.json"));
    const window = inventory.object;
    try equal("2026-11-16T00:00:00Z", window.get("since").?.string);
    try equal("2026-11-17T00:00:00Z", window.get("until").?.string);
    const row = inventory.object.get("files").?.array.items[0];
    if (row.object.get("parse_errors").?.integer != 1) return error.ExtractionParseCoverage;
    const digest_path = row.object.get("digest").?.string;
    const digest = try Dir.cwd().readFileAlloc(h.io, digest_path, h.a, .limited(1024 * 1024));
    try contains(digest, "UNTRUSTED TRANSCRIPT EVIDENCE");
    try contains(digest, "[sensitive line omitted]");
    if (std.mem.indexOf(u8, digest, secret) != null or std.mem.indexOf(u8, digest, "synthetic-not-real") != null or std.mem.indexOf(u8, digest, "outside window") != null) return error.PrivateReviewDisclosure;
    const messages = (try json(h.a, digest)).object.get("messages").?.array.items;
    if (messages.len != 3) return error.ExtractionWindow;
    const st = try Dir.cwd().statFile(h.io, digest_path, .{});
    if (st.permissions.toMode() & 0o777 != 0o600) return error.PrivateDigestPermissions;
    // A held extraction lock must reject before it can rewrite the inventory.
    const before = try h.effects();
    const lock = try Dir.cwd().openFile(h.io, try h.path("output/review/extract.lock"), .{ .lock = .exclusive, .lock_nonblocking = true });
    defer lock.close(h.io);
    _ = try h.run(&.{ "session-learning", "extract", "--since", "2026-11-16T00:00:00Z", "--until", "2026-11-17T00:00:00Z", "--pi-root", try h.path("sessions"), "--out", try h.path("output/review") }, "", 1);
    try equal(before, try h.effects());
}
fn extractSymlinkRoots(h: *Harness) !void {
    try h.write("source/project/session.jsonl", try std.json.Stringify.valueAlloc(h.a, .{ .type = "session", .cwd = try h.path("workspace-link/project") }, .{}));
    const header = try h.read("source/project/session.jsonl");
    try h.write("source/project/session.jsonl", try std.mem.concat(h.a, u8, &.{ header, "\n{\"timestamp\":\"2026-11-16T12:00:00Z\",\"message\":{\"role\":\"user\",\"content\":\"lasting evidence\"}}\n" }));
    try Dir.cwd().createDirPath(h.io, try h.path("workspace/project"));
    try Dir.cwd().symLink(h.io, try h.path("workspace"), try h.path("workspace-link"), .{});
    try Dir.cwd().symLink(h.io, try h.path("source"), try h.path("source-link"), .{});
    for ([_][]const u8{ "--pi-root", "--claude-root" }) |flag| {
        var baseline: ?[]const u8 = null;
        for ([_][]const u8{ "source", "source-link" }) |root| {
            const result = try h.run(&.{ "session-learning", "extract", "--since", "2026-11-16T00:00:00Z", "--until", "2026-11-17T00:00:00Z", flag, try h.path(root), "--out", try h.path("output/review") }, "", 0);
            try contains(result.stdout, "\"pending_review\":1");
            const inventory = try h.read("output/review/inventory.json");
            if (baseline) |expected| try equal(expected, inventory) else baseline = inventory;
            for ([_][]const u8{ "workspace", "workspace-link" }) |excluded| {
                const skipped = try h.run(&.{ "session-learning", "extract", "--since", "2026-11-16T00:00:00Z", "--until", "2026-11-17T00:00:00Z", flag, try h.path(root), "--out", try h.path("output/excluded"), "--exclude-cwd", try h.path(excluded) }, "", 0);
                try contains(skipped.stdout, "\"pending_review\":0");
                try contains(skipped.stdout, "\"skipped\":1");
            }
        }
    }
}
fn remoteQuoting(h: *Harness) !void {
    try h.env.put("JEEVES_HOST", "synthetic.invalid");
    try h.env.put("JEEVES_REMOTE_BIN", "/synthetic/b'in");
    try h.env.put("JEEVES_HOME", "/synthetic/home with spaces");
    try h.env.put("JEEVES_SSH", try h.path("tools/ssh"));
    const before = try h.effects();
    for ([_][]const u8{ "fish", "sh" }) |shell| {
        try h.env.put("JEEVES_REMOTE_SHELL", shell);
        const r = try h.run(&.{ "new", "topic with ' \" ; $(synthetic)", "--no-project" }, "", 1);
        try contains(r.stderr, "no local fallback");
    }
    try equal(before, try h.effects());
}
fn workerLifecycle(h: *Harness) !void {
    try startManager(h);
    try Dir.cwd().createDirPath(h.io, try h.path("output/repo-a"));
    try h.write("output/brief.md", "# Delegated task\n");
    const launched = try json(h.a, (try h.run(&.{
        "worker",  "launch",
        "--name",  "worker-a",
        "--task",  "task.1",
        "--cwd",   try h.path("output/repo-a"),
        "--brief", try h.path("output/brief.md"),
    }, "", 0)).stdout);
    try equal("launched", launched.object.get("phase").?.string);
    try equal("worker-a", launched.object.get("name").?.string);
    const project_id = launched.object.get("session_id").?.string;
    if (std.mem.eql(u8, project_id, "session:1")) return error.WorkerInManagerSession;
    try equal("worker-a", launched.object.get("title").?.string);
    const initial = try json(h.a, try h.read("output/rex-state.json"));
    try equal("repo-a", initial.object.get("sessions").?.array.items[1].object.get("label").?.string);
    if (try windowCount(h) != 2) return error.UnusedWorkerWindow;
    // Changing session must not bypass the editing lock.
    const conflict = try h.run(&.{
        "worker",    "launch",
        "--name",    "worker-b",
        "--task",    "task.2",
        "--cwd",     try h.path("output/repo-a"),
        "--brief",   try h.path("output/brief.md"),
        "--session", "Review",
    }, "", 1);
    try contains(conflict.stderr, "already has an editing worker worker-a");
    // A read-only worker on the same cwd is permitted.
    const ro = try json(h.a, (try h.run(&.{
        "worker",      "launch",
        "--name",      "worker-ro",
        "--title",     "Review storage tests",
        "--task",      "task.3",
        "--cwd",       try h.path("output/repo-a"),
        "--brief",     try h.path("output/brief.md"),
        "--read-only",
    }, "", 0)).stdout);
    try equal("launched", ro.object.get("phase").?.string);
    try equal(project_id, ro.object.get("session_id").?.string);
    try equal("Review storage tests", ro.object.get("title").?.string);
    const transport = try json(h.a, try h.read("output/rex-state.json"));
    try equal("Review storage tests", transport.object.get("windows").?.array.items[2].object.get("label").?.string);
    const listed = try json(h.a, (try h.run(&.{ "worker", "list", "--json" }, "", 0)).stdout);
    if (listed.object.get("workers").?.array.items.len != 2) return error.WorkerListCount;
    try equal("running", listed.object.get("workers").?.array.items[0].object.get("live").?.string);
    try contains((try h.run(&.{ "worker", "list" }, "", 0)).stdout, "worker-a");
    // Stopping removes receipt and frees cwd for another editing worker.
    try h.write("rex-mode", "idle-shell");
    const stopped = try json(h.a, (try h.run(&.{ "worker", "stop", "worker-a" }, "", 0)).stdout);
    try equal("stopped", stopped.object.get("phase").?.string);
    if (!stopped.object.get("tab_closed").?.bool) return error.WorkerTabNotClosed;
    const remaining = (try json(h.a, try h.read("output/rex-state.json"))).object.get("windows").?.array.items;
    if (remaining.len != 2) return error.WrongWorkerTabClosed;
    try equal("Jeeves agent", remaining[0].object.get("label").?.string);
    try equal(ro.object.get("window_id").?.string, remaining[1].object.get("window_id").?.string);
    try h.write("rex-mode", "");
    const relaunched = try json(h.a, (try h.run(&.{
        "worker",    "launch",
        "--name",    "worker-b",
        "--task",    "task.2",
        "--cwd",     try h.path("output/repo-a"),
        "--brief",   try h.path("output/brief.md"),
        "--session", "Review",
    }, "", 0)).stdout);
    const overridden = try json(h.a, try h.read("output/rex-state.json"));
    const group = overridden.object.get("sessions").?.array.items[2];
    try equal("Review", group.object.get("label").?.string);
    try equal(group.object.get("session_id").?.string, relaunched.object.get("session_id").?.string);

    try h.write("rex-mode", "duplicate-sessions");
    const ambiguous = try h.run(&.{ "worker", "launch", "--name", "another", "--task", "task.4", "--cwd", try h.path("output/repo-a"), "--brief", try h.path("output/brief.md"), "--session", "Jeeves", "--read-only" }, "", 1);
    try contains(ambiguous.stderr, "multiple sessions named 'Jeeves'");
    if (try windowCount(h) != 3) return error.AmbiguousWorkerCreated;
}

fn intercomNativeClient(h: *Harness) !void {
    // Use a short /tmp state_dir so control.sock fits within macOS's 104-byte sun_path limit.
    const short_state = try std.fmt.allocPrint(h.a, "/tmp/jv-ic-{d}", .{std.c.getpid()});
    Dir.cwd().deleteTree(h.io, short_state) catch {};
    defer Dir.cwd().deleteTree(h.io, short_state) catch {};
    const intercom_dir = try std.fs.path.join(h.a, &.{ short_state, "intercom" });
    try Dir.cwd().createDirPath(h.io, intercom_dir);
    var cfg = try json(h.a, try h.read("home/config/jeeves.json"));
    try cfg.object.put(h.a, "state_dir", .{ .string = short_state });
    try h.write("home/config/jeeves.json", try std.json.Stringify.valueAlloc(h.a, cfg, .{}));

    const sock_path = try std.fs.path.join(h.a, &.{ intercom_dir, "control.sock" });
    const addr = try std.Io.net.UnixAddress.init(sock_path);
    var server = try addr.listen(h.io, .{});
    defer server.deinit(h.io);

    const ServerCtx = struct {
        io: std.Io,
        server: *std.Io.net.Server,
        seen: std.array_list.Managed([]const u8),
        a: A,
        fn serve(ctx: *@This()) void {
            var count: usize = 0;
            while (count < 4) : (count += 1) {
                var stream = ctx.server.accept(ctx.io) catch return;
                defer stream.close(ctx.io);
                var rb: [4096]u8 = undefined;
                var reader = stream.reader(ctx.io, &rb);
                const req = reader.interface.allocRemaining(ctx.a, .limited(65536)) catch return;
                ctx.seen.append(req) catch return;
                var wb: [4096]u8 = undefined;
                var writer = stream.writer(ctx.io, &wb);
                const reply = if (count == 3)
                    "{\"ok\":false,\"error\":\"no pending inbound ask with id missing-1\"}\n"
                else
                    "{\"ok\":true,\"id\":\"msg-1\",\"delivery\":\"delivered\"}\n";
                writer.interface.writeAll(reply) catch return;
                writer.interface.flush() catch return;
            }
        }
    };
    var ctx: ServerCtx = .{ .io = h.io, .server = &server, .seen = .init(h.a), .a = h.a };
    var future = try h.io.concurrent(ServerCtx.serve, .{&ctx});
    defer future.cancel(h.io);

    try contains((try h.run(&.{ "intercom", "list" }, "", 0)).stdout, "\"ok\":true");
    try contains((try h.run(&.{ "intercom", "send", "--to", "worker-1", "--text", "-" }, "Hello from stdin\n", 0)).stdout, "\"ok\":true");
    try contains((try h.run(&.{ "intercom", "ask", "--to", "worker-1", "--text", "Need answer" }, "", 0)).stdout, "\"ok\":true");
    const bad = try h.run(&.{ "intercom", "reply", "--id", "missing-1", "--text", "Late" }, "", 1);
    try contains(bad.stdout, "\"ok\":false");
    try contains(bad.stderr, "no pending inbound ask");
    future.await(h.io);
    try contains(ctx.seen.items[0], "\"op\":\"list\"");
    try contains(ctx.seen.items[1], "Hello from stdin");
    try contains(ctx.seen.items[2], "\"expectsReply\":true");
    try contains(ctx.seen.items[3], "\"op\":\"reply\"");
    // Verify node was never spawned by any client command.
    var calls = try Dir.cwd().openDir(h.io, try h.path("calls"), .{ .iterate = true });
    defer calls.close(h.io);
    var it = calls.iterate();
    if (try it.next(h.io) != null) return error.NativeIntercomSpawnedExternalTool;
}

fn watchInboxAndInspectFilter(h: *Harness) !void {
    // 1. watch includes inbox in TaskEvent and wakes when inbox changes.
    try h.write("br-response", "[{\"id\":\"req.1\",\"title\":\"New inbox request\"}]\n");
    _ = try h.run(&.{ "watch", "--checks", "1", "--interval", "0" }, "", 0);
    const ev = (try h.run(&.{"events"}, "", 0)).stdout;
    try contains(ev, "\"inbox\":[{\"id\":\"req.1\",\"title\":\"New inbox request\"}]");
    // 2. start.inspect skips unrelated tabs before probing foreground processes.
    try startManager(h);
    try h.write("output/brief.md", "# Brief\n");
    try Dir.cwd().createDirPath(h.io, try h.path("output/repo"));
    _ = try h.run(&.{ "worker", "launch", "--name", "other-tab", "--task", "t.1", "--cwd", try h.path("output/repo"), "--brief", try h.path("output/brief.md") }, "", 0);
    const st = try json(h.a, (try h.run(&.{ "status", "--json" }, "", 0)).stdout);
    try equal("existing-unmanaged-claude", st.object.get("manager").?.object.get("phase").?.string);
}

fn reportsResilientAndSelfWrite(h: *Harness) !void {
    try h.write("home/.jj/repo-marker", "fixture repository\n");
    try h.write("home/projects/INDEX.md", "# Projects\n\n| Project | Unread | What's new |\n| --- | --- | --- |\n");
    try h.write("home/projects/beta/progress.md", "# Beta: progress\n\n## Unread   \n\n* **2026-11-16** Star bullet entry.\n\n## Log \n");
    try h.write("home/projects/beta/decisions.md", "# Beta: decisions\n\n## Unread\n\n## Log\n");
    try contains((try h.run(&.{ "unread", "beta" }, "", 0)).stdout, "Star bullet entry.");
    _ = try h.run(&.{ "note", "beta", "--whats-new", "Added via note" }, "Manager self-note.\n", 0);
    try contains((try h.run(&.{ "unread", "beta" }, "", 0)).stdout, "Manager self-note.");
    // projects-watch must not spuriously wake on the manager's own note self-write.
    try equal("", (try h.run(&.{ "projects-watch", "--poll", "0", "--checks", "1" }, "", 0)).stdout);
}

fn expectAgyAuto(args: []const Value) !void {
    try equal("auto", argValue(args, "--mode") orelse return error.MissingAgyMode);
    for (args) |arg| if (std.mem.eql(u8, arg.string, "--dangerously-skip-permissions")) return error.AgyPermissionsBypassed;
}

fn agyManagerAndDeputy(h: *Harness) !void {
    try installedPackage(h);
    var cfg = try json(h.a, try h.read("home/config/jeeves.json"));
    try cfg.object.put(h.a, "agents", try json(h.a, "{\"manager\":{\"program\":\"agy\"},\"worker\":{\"program\":\"agy\"}}"));
    try h.write("home/config/jeeves.json", try std.json.Stringify.valueAlloc(h.a, cfg, .{}));
    try h.write("home/.agents/hooks.json", "{\"jeeves-damage-control\":{\"PreToolUse\":[{\"matcher\":\"run_command\",\"hooks\":[{\"command\":\"./guard.sh\"}]}]}}\n");

    const started = try json(h.a, (try h.run(&.{"start"}, "", 0)).stdout);
    try equal("launched", started.object.get("phase").?.string);

    const manager = try launchArgs(h, "Jeeves agent");
    try equal("gemini-4-neon", argValue(manager, "--model") orelse return error.MissingAgyModel);
    try equal("high", argValue(manager, "--effort") orelse return error.MissingAgyEffort);
    try expectAgyAuto(manager);
    if (argValue(manager, "--append-system-prompt") != null) return error.UnexpectedClaudeFlag;
    try contains(argValue(manager, "-i") orelse return error.MissingAgyPrompt, "Follow the Startup section");
    var has_env_scrub = false;
    var has_rules_dir = false;
    const expected_rules_dir = try h.path("state/agy/manager");
    for (manager, 0..) |arg, idx| {
        if (std.mem.eql(u8, arg.string, "ANTIGRAVITY_CONVERSATION_ID")) has_env_scrub = true;
        if (std.mem.eql(u8, arg.string, "--add-dir") and idx + 1 < manager.len and std.mem.eql(u8, manager[idx + 1].string, expected_rules_dir)) has_rules_dir = true;
    }
    if (!has_env_scrub) return error.MissingAgyEnvScrub;
    if (!has_rules_dir) return error.MissingAgyRulesDir;

    const manager_rules = try h.read("state/agy/manager/AGENTS.md");
    try contains(manager_rules, "Antigravity CLI (agy)");
    try contains(manager_rules, "events --wait");
    try contains(manager_rules, "IsDaemon: true");
    try contains(manager_rules, "invoke_subagent");
    if (std.mem.indexOf(u8, manager_rules, "Start a single Monitor on") != null) return error.ClaudePromptLeakedToAgy;

    // Live inspection matches agy foreground process.
    try h.write("rex-mode", "agy");
    const st = try json(h.a, (try h.run(&.{ "status", "--json" }, "", 0)).stdout);
    try equal("existing-unmanaged-agy", st.object.get("manager").?.object.get("phase").?.string);
    try h.write("rex-mode", "");

    // Deputy inherits agy + model + high effort and gets isolated compaction-safe rules.
    try h.write("output/ledger.json", "[{\"id\":\"epic\",\"issue_type\":\"epic\"},{\"id\":\"task.1\",\"status\":\"in_progress\",\"assignee\":\"jeeves\"}]");
    _ = try h.run(&.{ "deputy", "alpha", "epic" }, "", 0);
    const deputy_args = try launchArgs(h, "Jeeves deputy: alpha");
    try equal("gemini-4-neon", argValue(deputy_args, "--model") orelse return error.MissingDeputyAgyModel);
    try equal("high", argValue(deputy_args, "--effort") orelse return error.MissingDeputyAgyEffort);
    try expectAgyAuto(deputy_args);
    const deputy_rules = try h.read("state/deputies/alpha/agy/manager/AGENTS.md");
    try contains(deputy_rules, "projects/jeeves/handoff-alpha.md");
    try contains(deputy_rules, "Leave inbox triage to the main manager.");
    try contains(deputy_rules, "events --wait");

    // Interview runs without manager rules dir.
    _ = try h.run(&.{ "new", "Agy topic", "--no-project" }, "", 0);
    const interview_args = try launchArgs(h, "Jeeves intake: Agy topic");
    try equal("gemini-4-neon", argValue(interview_args, "--model") orelse return error.MissingInterviewAgyModel);
    try expectAgyAuto(interview_args);
    for (interview_args) |arg| if (std.mem.eql(u8, arg.string, "--add-dir")) return error.InterviewLoadedManagerRules;

    // Worker launch writes compaction-safe worker intercom rules and uses worker wrapper.
    try Dir.cwd().createDirPath(h.io, try h.path("output/repo-agy"));
    try h.write("output/brief.md", "# Agy worker brief\n");
    const w = try json(h.a, (try h.run(&.{
        "worker",  "launch",
        "--name",  "agy-w1",
        "--task",  "task.1",
        "--cwd",   try h.path("output/repo-agy"),
        "--brief", try h.path("output/brief.md"),
    }, "", 0)).stdout);
    try equal("launched", w.object.get("phase").?.string);
    try expectAgyAuto(try launchArgs(h, "agy-w1"));
    const worker_rules = try h.read("state/workers/agy/agy-w1/AGENTS.md");
    try contains(worker_rules, "events --wait");
    try contains(worker_rules, "IsDaemon: true");
    const brief = (try h.run(&.{ "prompt", "show", "worker-brief" }, "", 0)).stdout;
    try contains(brief, "events --wait");
    try contains(brief, "IsDaemon: true");
    try contains(brief, "'--mode' 'auto'");

    _ = try h.run(&.{"watchdog"}, "", 0);
    try expectAgyAuto(try launchArgs(h, "Jeeves watchdog"));
    try learningFixture(h);
    const learning = try json(h.a, (try h.run(&.{ "session-learning", "check" }, "", 0)).stdout);
    try expectAgyAuto(try launchArgs(h, learning.object.get("agent_name").?.string));

    // Doctor reports agy defaults, version probe, and PreToolUse hook evidence.
    const doc = try h.invoke(&.{"doctor"}, "");
    try contains(doc.stdout, "manager agent: agy;");
    try contains(doc.stdout, "model: gemini-4-neon (built-in default); thinking: high (built-in default)");
    try contains(doc.stdout, "ok Antigravity (agy):");
    try contains(doc.stdout, "ok Antigravity (agy) permission rules (optional): PreToolUse hook found:");
}

fn agyEventsWait(h: *Harness) !void {
    // --follow and --wait are mutually exclusive.
    try contains((try h.run(&.{ "events", "--follow", "--wait" }, "", 2)).stderr, "mutually exclusive");
    // Already-pending event wakes and exits immediately.
    try h.write("state/events.jsonl", "{\"event\":\"ready-now\"}\n");
    try equal("{\"event\":\"ready-now\"}\n", (try h.run(&.{ "events", "--wait", "--no-projects" }, "", 0)).stdout);

    // Spawn events --wait while empty, then append an intercom event from another thread.
    const stdout_path = try h.path("capture/wait-stdout");
    const stderr_path = try h.path("capture/wait-stderr");
    try Dir.cwd().createDirPath(h.io, try h.path("capture"));
    const out_file = try Dir.cwd().createFile(h.io, stdout_path, .{ .permissions = .fromMode(0o600) });
    defer out_file.close(h.io);
    const err_file = try Dir.cwd().createFile(h.io, stderr_path, .{ .permissions = .fromMode(0o600) });
    defer err_file.close(h.io);
    var child = try std.process.spawn(h.io, .{
        .argv = &.{ h.binary, "events", "--wait", "--poll", "0.05", "--no-projects" },
        .environ_map = &h.env,
        .cwd = .{ .path = try h.path("home") },
        .stdin = .ignore,
        .stdout = .{ .file = out_file },
        .stderr = .{ .file = err_file },
    });
    try std.Io.sleep(h.io, .fromMilliseconds(120), .awake);
    try h.write("state/intercom/inbox.jsonl", "{\"event\":\"message\",\"text\":\"wake up agy\"}\n");
    const term = try child.wait(h.io);
    if (term != .exited or term.exited != 0) return error.EventsWaitFailed;
    try equal("{\"event\":\"message\",\"text\":\"wake up agy\"}\n", try h.read("capture/wait-stdout"));
    // Second non-blocking drain must be empty because cursor was committed before exit.
    try equal("", (try h.run(&.{"events"}, "", 0)).stdout);
}

fn agyIntakeProvenance(h: *Harness) !void {
    try h.write("br-response", "{\"id\":\"synthetic.agy\"}\n");
    const app_data = try h.path("agy-app");
    try h.write("agy-app/brain/conv-123/.system_generated/logs/transcript.jsonl", "{}\n");
    try h.env.put("ANTIGRAVITY_CONVERSATION_ID", "conv-123");
    try h.env.put("ANTIGRAVITY_APP_DATA_DIR", app_data);
    _ = try h.run(&.{ "intake", "--track", "--title", "From agy", "--brief", "Track this item.", "--no-project" }, "", 0);
    const ev = try h.evidence();
    try contains(ev, "From harness: agy");
    try contains(ev, "From session_id: conv-123");
    try contains(ev, "conv-123/.system_generated/logs/transcript.jsonl");
}

fn agyExtractAndSpringClean(h: *Harness) !void {
    const secret = "ghp_Xy9ZXy9ZXy9ZXy9ZXy9ZXy9Z";
    const transcript =
        "{\"step_index\":0,\"type\":\"USER_INPUT\",\"created_at\":\"2026-11-16T12:00:00Z\",\"content\":\"<USER_REQUEST>\\nReview synthetic agy work with " ++ secret ++ "\\n</USER_REQUEST>\\n<ADDITIONAL_METADATA>ignore me</ADDITIONAL_METADATA>\"}\n" ++
        "{\"step_index\":1,\"type\":\"PLANNER_RESPONSE\",\"created_at\":\"2026-11-16T12:00:05Z\",\"content\":\"calling tool\",\"tool_calls\":[{\"name\":\"read_file\"}]}\n" ++
        "{\"step_index\":2,\"type\":\"PLANNER_RESPONSE\",\"created_at\":\"2026-11-16T12:01:00Z\",\"content\":\"Done reviewing synthetic agy work.\"}\n";
    try h.write(".gemini/antigravity-cli/brain/conv-agy-1/.system_generated/logs/transcript.jsonl", transcript);
    try h.write(".gemini/antigravity-cli/brain/conv-agy-1/.system_generated/logs/transcript_full.jsonl", transcript);
    try h.write(".gemini/config/skills/demo-agy/SKILL.md", "# Synthetic agy skill\n");
    try h.write(".gemini/config/mcp_config.json", "{\"mcpServers\":{\"agy-demo\":{\"command\":\"/synthetic/missing-agy-mcp\"}}}\n");

    const extracted = try h.run(&.{
        "session-learning",
        "extract",
        "--since",
        "2026-11-16T00:00:00Z",
        "--until",
        "2026-11-17T00:00:00Z",
        "--agy-root",
        try h.path(".gemini/antigravity-cli/brain"),
        "--out",
        try h.path("output/agy-review"),
    }, "", 0);
    try contains(extracted.stdout, "\"pending_review\":1");
    const inv = try json(h.a, try h.read("output/agy-review/inventory.json"));
    const row = inv.object.get("files").?.array.items[0];
    try equal("agy", row.object.get("source").?.string);
    try contains(row.object.get("session_id").?.string, "conv-agy-1-");
    const digest = try Dir.cwd().readFileAlloc(h.io, row.object.get("digest").?.string, h.a, .limited(1024 * 1024));
    try contains(digest, "Review synthetic agy work");
    try contains(digest, "Done reviewing synthetic agy work.");
    try contains(digest, "[TOKEN]");
    if (std.mem.indexOf(u8, digest, secret) != null) return error.AgySecretLeaked;
    if (std.mem.indexOf(u8, digest, "ignore me") != null) return error.AgyMetadataNotStripped;
    const msgs = (try json(h.a, digest)).object.get("messages").?.array.items;
    if (msgs.len != 2) return error.AgyToolTurnNotSkipped;

    // Coordinator exclusion via state/coordinator-sessions.jsonl.
    try learningFixture(h);
    var lc = try json(h.a, try h.read("home/config/session-learning.json"));
    try lc.object.getPtr("sources").?.object.put(h.a, "agy", .{ .string = try h.path(".gemini/antigravity-cli/brain") });
    try h.write("home/config/session-learning.json", try std.json.Stringify.valueAlloc(h.a, lc, .{}));
    try h.write("state/coordinator-sessions.jsonl", "{\"conversation_id\":\"coord-agy-1\"}\n");
    try h.env.put("FIXTURE_NOW", "1800000000");
    _ = try h.run(&.{ "session-learning", "check" }, "", 0);
    try h.write(".gemini/antigravity-cli/brain/coord-agy-1/.system_generated/logs/transcript.jsonl", "{\"type\":\"USER_INPUT\",\"created_at\":\"2027-01-15T08:00:00Z\",\"content\":\"coordinator wakeup\"}\n");
    try h.env.put("FIXTURE_NOW", "1800003600");
    const check_res = try json(h.a, (try h.run(&.{ "session-learning", "check" }, "", 0)).stdout);
    if (check_res.object.get("quiet_since").?.integer != 1800000000) return error.AgyCoordinatorResetQuietTimer;

    // jeeves-spring-clean discovers agy skills, MCP servers, and brain transcripts (with redaction).
    const sc = try h.run(&.{"spring-clean"}, "", 0);
    if (std.mem.indexOf(u8, sc.stdout, secret) != null) return error.SpringCleanAgySecretLeaked;
    try contains(sc.stdout, "demo-agy");
    try contains(sc.stdout, "agy-demo");
    try contains(sc.stdout, "conv-agy-1");
}

const scenarios = [_]Scenario{
    .{ .name = "agy-manager-and-deputy", .run = agyManagerAndDeputy },
    .{ .name = "agy-events-wait", .run = agyEventsWait },
    .{ .name = "agy-intake-provenance", .run = agyIntakeProvenance },
    .{ .name = "agy-extract-and-spring-clean", .run = agyExtractAndSpringClean },
    .{ .name = "worker-lifecycle", .run = workerLifecycle },
    .{ .name = "intercom-native-client", .run = intercomNativeClient },
    .{ .name = "watch-inbox-and-inspect-filter", .run = watchInboxAndInspectFilter },
    .{ .name = "reports-resilient-and-self-write", .run = reportsResilientAndSelfWrite },
    .{ .name = "agents-default-idle", .run = agentsDefault },
    .{ .name = "agents-models-idle", .run = agentsModels },
    .{ .name = "agents-claude-worker-idle", .run = agentsClaude },
    .{ .name = "agents-claude-default-idle", .run = agentsClaudeDefault },
    .{ .name = "agents-deputy-idle", .run = agentsDeputy },
    .{ .name = "agents-watchdog-idle", .run = agentsWatchdog },
    .{ .name = "agents-empty-selection-idle", .run = agentsEmpty },
    .{ .name = "agents-unsupported", .run = agentsRefused },
    .{ .name = "agents-deputy-unsupported", .run = agentsDeputyRefused },
    .{ .name = "agents-watchdog-unsupported", .run = agentsWatchdogRefused },
    .{ .name = "agents-invalid-thinking", .run = agentsInvalidThinking },
    .{ .name = "learning-admission-guards", .run = learningGuards },
    .{ .name = "learning-idle-trigger", .run = learningIdle },
    .{ .name = "learning-nothing-reviewable", .run = learningNoReview },
    .{ .name = "learning-watchdog-output", .run = learningWatchdog },
    .{ .name = "learning-coordinator-output", .run = learningCoordinators },
    .{ .name = "init-missing-prerequisite", .run = initPrerequisites },
    .{ .name = "extract-private-review", .run = extractPrivateReview },
    .{ .name = "extract-symlink-roots", .run = extractSymlinkRoots },
    .{ .name = "remote-shell-quoting", .run = remoteQuoting },
    .{ .name = "herdr-read-only-topology", .run = herdrStatus },
    .{ .name = "intercom-bridge-wiring", .run = intercomWiring },
    .{ .name = "rex-manager-lifecycle", .run = managerLifecycle },
    .{ .name = "rex-ambiguity-and-remote", .run = rexAmbiguity },
    .{ .name = "rex-uncertain-launch", .run = uncertainLaunch },
    .{ .name = "rex-closed-launch", .run = closedLaunch },
    .{ .name = "stop-manager", .run = stopManager },
    .{ .name = "new-interview-isolation", .run = interview },
    .{ .name = "deputy-release-lifecycle", .run = deputyLifecycle },
    .{ .name = "watchdog-idle", .run = watchdogIdle },
    .{ .name = "watchdog-dispatch-replacement", .run = watchdogActive },
    .{ .name = "spring-populated-sections", .run = springSections },
    .{ .name = "reports-roundtrip", .run = reports },
    .{ .name = "skills-and-prompt", .run = skills },
    .{ .name = "skills-install-ownership", .run = skillInstall },
    .{ .name = "remote-fail-closed", .run = remote },
    .{ .name = "intake-track-drive", .run = intake },
    .{ .name = "intake-drop", .run = intakeDrop },
    .{ .name = "intercom-contract-missing", .run = intercomRefusal },
    .{ .name = "deputy-main-only", .run = ownershipRefusals },
    .{ .name = "restart-handoff-refusal", .run = restartRefusal },
    .{ .name = "herdr-no-caller", .run = herdrRefusal },
    .{ .name = "watch-empty-heartbeat", .run = watch },
    .{ .name = "maintenance-read-only", .run = inventories },
    .{ .name = "projects-watch-stable", .run = projectsWatch },
    .{ .name = "learning-policy-missing", .run = learningRefusal },
    .{ .name = "init-home", .run = initHome },
    .{ .name = "doctor-read-only", .run = doctor },
    .{ .name = "audit-extract-accountnozzle", .run = extractAccount },
    .{ .name = "audit-extract-key-boundary", .run = extractKey },
    .{ .name = "audit-extract-bearer-formfeed", .run = extractBearer },
    .{ .name = "audit-extract-nbsp", .run = extractSpace },
    .{ .name = "extract-normal", .run = extractNormal },
    .{ .name = "audit-beads-object", .run = beadsObject },
    .{ .name = "audit-beads-null", .run = beadsNull },
    .{ .name = "audit-beads-issues-null", .run = beadsIssuesNull },
    .{ .name = "audit-credential-jwt-dash", .run = credentials },
    .{ .name = "audit-duration-subnanoseconds", .run = duration },
    .{ .name = "cli-basics", .run = basic },
    .{ .name = "tasks-empty", .run = tasks },
    .{ .name = "events-cursors", .run = events },
};

fn fingerprint(bytes: []const u8) [64]u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    return std.fmt.bytesToHex(digest, .lower);
}
fn runAll(init: std.process.Init, args: []const []const u8) !void {
    if (args.len != 4) return error.Usage;
    const a = init.arena.allocator();
    const io = init.io;
    const helper = try Dir.cwd().realPathFileAlloc(io, args[0], a);
    const binary = try Dir.cwd().realPathFileAlloc(io, args[1], a);
    const spring_binary = try Dir.cwd().realPathFileAlloc(io, args[2], a);
    const learning_binary = try Dir.cwd().realPathFileAlloc(io, args[3], a);
    try Dir.cwd().createDirPath(io, ".agents/plans/integration-tests");
    const base = try Dir.cwd().realPathFileAlloc(io, ".agents/plans/integration-tests", a);
    const scratch = try std.fs.path.join(a, &.{ base, try std.fmt.allocPrint(a, "runs/{d}", .{std.c.getpid()}) });
    try Dir.cwd().createDirPath(io, scratch);
    try Dir.cwd().writeFile(io, .{ .sub_path = try std.fs.path.join(a, &.{ base, "last-run.txt" }), .data = scratch });
    std.debug.print("Integration evidence: {s}\n", .{scratch});
    var failures: usize = 0;
    for (scenarios) |scenario| {
        const root = try std.fs.path.join(a, &.{ scratch, scenario.name, "zig" });
        Dir.cwd().deleteTree(io, root) catch {};
        var h = try Harness.init(a, io, root, binary, spring_binary, learning_binary, helper);
        scenario.run(&h) catch |err| {
            std.debug.print("FAIL {s}: {s} (fixture retained at {s})\n", .{ scenario.name, @errorName(err), root });
            failures += 1;
            continue;
        };
        const actual = try h.evidence();
        try Dir.cwd().writeFile(io, .{ .sub_path = try std.fs.path.join(a, &.{ scratch, scenario.name, "zig.evidence" }), .data = actual });
        std.debug.print("PASS {s}\n", .{scenario.name});
        // Keep evidence, not temporary homes, on success.
        try Dir.cwd().deleteTree(io, root);
    }
    if (failures > 0) return error.IntegrationFailures;
    std.debug.print("{d} scenarios: {d} passed\n", .{ scenarios.len, scenarios.len });
}
pub fn main(init: std.process.Init) void {
    const args = init.minimal.args.toSlice(init.arena.allocator()) catch std.process.exit(1);
    const name = std.fs.path.basename(args[0]);
    for (tools) |tool| if (std.mem.eql(u8, name, tool)) {
        fake(init, args, name) catch |err| {
            std.debug.print("fixture {s}: {s}\n", .{ tool, @errorName(err) });
            std.process.exit(97);
        };
        return;
    };
    runAll(init, args) catch |err| {
        std.debug.print("integration: {s}\n", .{@errorName(err)});
        std.process.exit(1);
    };
}
