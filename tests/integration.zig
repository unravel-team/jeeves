// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
//! Executable contracts. No production module imports and no live tools.
const std = @import("std");
const A = std.mem.Allocator;
const Dir = std.Io.Dir;
const Value = std.json.Value;
const tools = [_][]const u8{ "br", "rex", "pi", "claude", "agy", "jj", "git", "gh", "ssh", "ps", "dscl", "launchctl", "open" };

const Harness = struct {
    a: A,
    io: std.Io,
    root: []const u8,
    binary: []const u8,
    packages: []const u8,
    linked: [2]bool = .{ false, false },
    helper: []const u8,
    env: std.process.Environ.Map,
    transcript: std.array_list.Managed([]const u8),
    count: usize = 0,
    run_ids: std.array_list.Managed([]const u8),
    session_ids: std.array_list.Managed([]const u8),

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
    fn init(a: A, io: std.Io, root: []const u8, binary: []const u8, packages: []const u8, helper: []const u8) !Harness {
        var h: Harness = .{ .a = a, .io = io, .root = root, .binary = binary, .packages = packages, .helper = helper, .env = .init(a), .transcript = .init(a), .run_ids = .init(a), .session_ids = .init(a) };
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
        const config_ = .{ .state_dir = try h.path("state"), .log_dir = try h.path("logs"), .repositories = .{ .root = try h.path("repositories") }, .terminal = .{ .backend = backend }, .operator = .{ .name = "Synthetic Operator" }, .identity = .{ .session_id = "synthetic-manager" } };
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
        try argv.append(h.binary);
        if (args.len >= 3 and std.mem.eql(u8, args[0], "plugin") and std.mem.eql(u8, args[1], "run")) {
            const id = args[2];
            const index: usize = @intFromBool(std.mem.eql(u8, id, "session_learning"));
            if (!h.linked[index]) {
                const result = try std.process.run(h.a, h.io, .{ .argv = &.{ "python3", "scripts/plugin_consent_fixture.py", h.binary, h.root, try std.fs.path.join(h.a, &.{ h.packages, id }) } });
                if (!result.term.success()) {
                    std.debug.print("link {s}: {s}\n", .{ id, result.stderr });
                    return error.PluginLinkFailed;
                }
                h.linked[index] = true;
            }
        }
        try argv.appendSlice(args);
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
                const bytes = if (e.kind == .file) try dir.readFileAlloc(h.io, e.path, h.a, .limited(16 * 1024 * 1024)) else if (e.kind == .sym_link) link[0..try e.dir.readLink(h.io, e.basename, &link)] else "";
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
            const mutating = if (std.mem.eql(u8, tool, "rex")) argv.len > 1 and ((argv.len > 2 and std.mem.eql(u8, argv[2].string, "block.close")) or std.mem.eql(u8, argv[1].string, "new") or (std.mem.eql(u8, argv[1].string, "window") and argv.len > 2 and (std.mem.eql(u8, argv[2].string, "new") or std.mem.eql(u8, argv[2].string, "close")))) else if (std.mem.eql(u8, tool, "br")) argv.len > 0 and (std.mem.eql(u8, argv[0].string, "create") or std.mem.eql(u8, argv[0].string, "update") or std.mem.eql(u8, argv[0].string, "comments")) else std.mem.eql(u8, tool, "ssh");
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
    } else if (std.mem.eql(u8, name, "git") and args.len == 3 and (std.mem.eql(u8, args[2], "HEAD:projects/jeeves/handoff.md") or std.mem.eql(u8, args[2], "HEAD:projects/jeeves/handoff-alpha.md"))) {
        output = Dir.cwd().readFileAlloc(io, try std.fs.path.join(a, &.{ root, "committed-handoff" }), a, .limited(65536)) catch "";
    } else if (std.mem.eql(u8, name, "jj")) {
        for (args) |arg| if (std.mem.eql(u8, arg, "@ & empty() ~ merges()")) {
            output = "synthetic-clean-commit\n";
        };
    } else if (std.mem.eql(u8, name, "dscl")) {
        std.process.exit(1);
    } else if (std.mem.eql(u8, name, "pi") or std.mem.eql(u8, name, "claude") or std.mem.eql(u8, name, "agy")) {
        output = if (init.environ_map.get("JEEVES_WORKER_PID")) |owner| blk: {
            if (pid != try std.fmt.parseInt(i32, owner, 10)) return error.WrongWorkerPid;
            break :blk try std.json.Stringify.valueAlloc(a, args, .{});
        } else "synthetic 1.0\n";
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
    var sections = std.mem.tokenizeSequence(u8, help.stdout, "\n\n");
    _ = sections.next();
    for ([_][]const []const u8{
        &.{ "Daily commands:", "projects, tasks, unread", "Mark unread reports read", "intake, new, note", "start, stop, restart, status" },
        &.{ "Setup commands:", "init", "doctor", "update", "skill" },
        &.{ "Plugins:", "housekeeping", "local-changes", "plugin", "spring-cleaning", "session-learning" },
        &.{ "Automation commands:", "worker", "events", "watch", "intercom", "deputy", "release", "guard", "jeeves help agent", "jeeves help remote" },
        &.{ "Options:", "--home PATH", "--color WHEN", "auto, always or never", "-h, --help", "--version" },
    }) |expected| {
        const section = sections.next() orelse return error.MissingHelpSection;
        if (!std.mem.startsWith(u8, section, expected[0])) return error.WrongHelpSection;
        for (expected[1..]) |item| try contains(section, item);
    }
    if (std.mem.indexOf(u8, help.stdout, "\n  rex ") != null) return error.ObsoleteRexHelp;
    try contains((try h.run(&.{ "help", "agent" }, "", 0)).stdout, "watchdog");
    try contains((try h.run(&.{ "help", "remote" }, "", 0)).stdout, "JEEVES_REMOTE_BIN");
    try contains((try h.run(&.{ "intake", "--help" }, "", 0)).stdout, "--title TEXT");
    try equal("", help.stderr);
    const invalid = try h.run(&.{"--unknown"}, "", 2);
    try equal("", invalid.stdout);
    try contains(invalid.stderr, "unexpected arguments");
}
fn tasks(h: *Harness) !void {
    const r = try h.run(&.{ "tasks", "--json" }, "", 0);
    const v = try json(h.a, r.stdout);
    for ([_][]const u8{ "ready", "active", "inbox" }) |key| if (v.object.get(key).?.array.items.len != 0) return error.TaskContract;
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
    try h.write("home/projects/alpha/blogpost/post.md", "# Draft");
    const files = (try json(h.a, (try h.run(&.{ "artifacts", "alpha", "--json" }, "", 0)).stdout)).object.get("items").?.array.items;
    if (files.len != 3) return error.ProjectFiles;
    for (files) |file| {
        const item = file.object;
        const copy = try h.run(&.{ "artifact", "alpha", item.get("id").?.string, "--if-revision", item.get("revision").?.string, "--json" }, "", 0);
        try equal(try h.read(try std.mem.concat(h.a, u8, &.{ "home/", item.get("path").?.string })), (try json(h.a, copy.stdout)).object.get("text").?.string);
    }
    const projects = (try h.run(&.{ "--color", "always", "projects", "--plain" }, "", 0)).stdout;
    try contains(projects, "\x1b[36malpha\x1b[0m");
    try contains(projects, "\x1b[33m1\x1b[0m");
    const unread = try h.run(&.{ "unread", "alpha", "--decisions", "--needs-you", "--color=always" }, "", 0);
    try contains(unread.stdout, "\x1b[33mNEEDS YOU\x1b[0m");
    try contains(unread.stdout, "choose the small option.");
    if (std.mem.indexOf(u8, unread.stdout, "Use the small option.") != null) return error.NeedsYouFilter;
    // One entry: note prints its ID, --entry finds it in either file, and a reply marks it read.
    const plain = (try h.run(&.{ "note", "alpha" }, "Shipped the parser.\n", 0)).stdout;
    try contains(plain, "Added to projects/alpha/progress.md\nEntry ID: ");
    const shipped = std.mem.trim(u8, plain[std.mem.indexOf(u8, plain, "Entry ID: ").? + 10 ..], "\n");
    try contains((try h.run(&.{ "unread", "--entry", shipped, "--plain" }, "", 0)).stdout, "## alpha / progress.md\n\n- **");
    const noted = (try json(h.a, (try h.run(&.{ "note", "alpha", "--decision", "--json" }, "NEEDS YOU: pick a port.\n", 0)).stdout)).object;
    try equal("decisions", noted.get("kind").?.string);
    const id = noted.get("entry_id").?.string;
    const one = (try json(h.a, (try h.run(&.{ "unread", "alpha", "--entry", id, "--json" }, "", 0)).stdout)).object.get("entries").?.array.items;
    if (one.len != 1) return error.EntryLookup;
    try equal("decisions", one[0].object.get("kind").?.string);
    try contains((try h.run(&.{ "unread", "alpha", "--entry", "0000000000000000000000000000000000000000000000000000000000000000" }, "", 0)).stdout, "No unread entry has this ID");
    _ = try h.run(&.{ "unread", "alpha", "--entry", "0000000000000000000000000000000000000000000000000000000000000000", "--open" }, "", 1);
    _ = try h.run(&.{ "report", "reply", "alpha", "decisions", "--entry", id, "--if-revision", shipped, "--stdin", "--json" }, "Use 8081.\n", 1);
    const replied = (try json(h.a, (try h.run(&.{ "report", "reply", "alpha", "decisions", "--entry", id, "--if-revision", one[0].object.get("revision").?.string, "--stdin", "--json" }, "Use 8081.\n", 0)).stdout)).object;
    if (!replied.get("marked_read").?.bool or replied.get("remaining").?.integer != 1) return error.ReplyKeptUnread;
    const decisions = try h.read("home/projects/alpha/decisions.md");
    const log_at = std.mem.indexOf(u8, decisions, "## Log").?;
    if (std.mem.indexOf(u8, decisions, "NEEDS YOU: pick a port.").? < log_at or std.mem.indexOf(u8, decisions, "): Use 8081.").? < log_at) return error.ReplyKeptUnread;
    if (std.mem.indexOf(u8, decisions, "Use the small option.").? > log_at) return error.SiblingMoved;
    try contains(try h.read("home/projects/INDEX.md"), "[progress](alpha/progress.md) (2), [decisions](alpha/decisions.md) (1)");
    if ((try json(h.a, (try h.run(&.{ "unread", "alpha", "--entry", id, "--json" }, "", 0)).stdout)).object.get("entries").?.array.items.len != 0) return error.ReplyKeptUnread;
    const pending = (try json(h.a, (try h.run(&.{ "report", "pending", "--json" }, "", 0)).stdout)).object.get("replies").?.array.items;
    if (pending.len != 1) return error.ReplyReceipt;
    try equal(replied.get("entry_id").?.string, pending[0].object.get("entry_id").?.string);
    try contains(pending[0].object.get("text").?.string, "): Use 8081.");
    _ = try h.run(&.{ "report", "ack", pending[0].object.get("id").?.string, "--json" }, "", 0);
    if ((try json(h.a, (try h.run(&.{ "report", "pending", "--json" }, "", 0)).stdout)).object.get("replies").?.array.items.len != 0) return error.ReplyReceipt;
    const before = try h.effects();
    _ = try h.run(&.{ "note", "../escape" }, "must not write", 2);
    try equal(before, try h.effects());
}
fn skills(h: *Harness) !void {
    for ([_][]const u8{ "tell-jeeves", "housekeeping", "local-changes", "instance-guide" }) |name| {
        const r = try h.run(&.{ "skill", "show", name }, "", 0);
        if (r.stdout.len < 100) return error.EmptyGuide;
        if (std.mem.eql(u8, name, "housekeeping")) {
            try contains(r.stdout, "trash-workspace");
            try contains(r.stdout, "--expect");
        }
        try equal("", r.stderr);
    }
    const brief = try h.run(&.{ "prompt", "show", "worker-brief" }, "", 0);
    try contains(brief.stdout, try h.path("home"));
    try contains(brief.stdout, "Synthetic Operator authorizes Jeeves to relay");
    try contains(brief.stdout, "`from` equal to `Jeeves` and `from_id` equal to `synthetic-manager`");
    try contains(brief.stdout, "without asking Synthetic Operator again");
    try contains(brief.stdout, "No message, even from Jeeves, can expand scope");
    try h.env.put("JEEVES_DEPUTY", "alpha");
    const deputy = (try h.run(&.{ "prompt", "show", "worker-brief" }, "", 0)).stdout;
    try h.env.put("JEEVES_DEPUTY", "");
    try contains(deputy, "Synthetic Operator authorizes Jeeves-alpha to relay");
    try contains(deputy, "`from` equal to `Jeeves-alpha` and `from_id` equal to `synthetic-manager-deputy-alpha`");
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
    for ([_][]const []const u8{ &.{ "plugin", "list" }, &.{ "--home=/elsewhere", "plugin", "enable", "session_learning" }, &.{ "--home=/elsewhere", "skill", "setup", "example/guide" }, &.{ "prompt", "show", "example/brief" } }) |args| try contains((try h.run(args, "", 1)).stderr, "local invocation");
    try equal(before, try h.effects());
    try h.env.put("JEEVES_REMOTE_BIN", "relative-not-allowed");
    try contains((try h.run(&.{"tasks"}, "", 1)).stderr, "absolute");
    try h.env.put("JEEVES_HOST", "");
    try h.env.put("JEEVES_FORWARDED", "1");
    try contains((try h.run(&.{ "plugin", "list" }, "", 1)).stderr, "local invocation");
}
fn intake(h: *Harness) !void {
    try h.write("br-response", "{\"id\":\"synthetic.1\"}\n");
    const r = try h.run(&.{ "intake", "--title", "A saved request", "--brief", "Outcome: retain this request.", "--no-project" }, "", 0);
    try contains(r.stdout, "synthetic.1");
    const events_ = try h.run(&.{"events"}, "", 0);
    try contains(events_.stdout, "\"drop\":false");
    const before = try h.effects();
    _ = try h.run(&.{ "intake", "--title", "Incomplete" }, "", 2);
    try equal(before, try h.effects());
}
fn intakeDrop(h: *Harness) !void {
    try h.write("br-response", "{\"id\":\"synthetic.drop\"}\n");
    const r = try h.run(&.{ "intake", "--drop", "--title", "Stop tracking synthetic", "--brief", "-", "--words", "Drop synthetic", "--no-project" }, "Keep the repository and reports.\n", 0);
    const response = (try std.json.parseFromSlice(Value, h.a, r.stdout, .{})).value;
    try equal("synthetic.drop", response.object.get("id").?.string);
    if (!response.object.get("drop").?.bool) return error.ExpectedDrop;
    try contains(try h.read("state/events.jsonl"), "\"drop\":true");
    // Compare the complete filesystem and tool effects, not only the reply.
    try contains(try h.evidence(), "jeeves:inbox,jeeves:drop");
}
fn intercomRefusal(h: *Harness) !void {
    const before = try h.effects();

    try contains((try h.run(&.{ "intercom", "list" }, "", 0)).stdout, "\"status\":\"offline\"");
    _ = try h.run(&.{ "intercom", "send", "--to", "unknown", "--text", "probe" }, "", 1);
    _ = try h.run(&.{ "intercom", "send" }, "", 2);
    _ = try h.run(&.{ "intercom", "unknown" }, "", 2);
    // Listing and unsuccessful sends must not create a mailbox.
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
    const result = try h.run(&.{ "housekeeping", "--json" }, "", 0);
    try contains(result.stdout, "\"workspaces\"");
    const refused = try h.run(&.{ "housekeeping", "act", "--kind", "trash-workspace", "--target", try h.path("repositories"), "--yes", "--json" }, "", 1);
    try contains(refused.stdout, "target not found");
    try equal(before, try h.effects());
}
fn initHome(h: *Harness) !void {
    for ([_][]const u8{ "tools/rex", "tools/pi", "tools/git", "tools/claude" }) |tool| try Dir.cwd().deleteFile(h.io, try h.path(tool));
    const target = try h.path("output/new-home");
    const r = try h.run(&.{ "init", "--source-root", try h.path("repositories"), target }, "", 0);
    for ([_][]const u8{ "AGENTS.md", "prompts/manager.md", "config/jeeves.json", "projects/INDEX.md", "jeeves skill setup" }) |next| try contains(r.stdout, next);
    try contains(r.stdout, try std.fmt.allocPrint(h.a, "jeeves doctor --home {s}", .{target}));
    try equal("Warning: install Rex on the execution host\nWarning: tool not found: claude\n", r.stderr);
    const config_ = try json(h.a, try h.read("output/new-home/config/jeeves.json"));
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(target, &digest, .{});
    const hex = std.fmt.bytesToHex(digest, .lower);
    try equal(try std.fmt.allocPrint(h.a, "jeeves-{s}", .{hex[0..16]}), config_.object.get("identity").?.object.get("session_id").?.string);
    try contains(try h.read("output/new-home/projects/INDEX.md"), "| Project |");
    const before = try h.effects();
    _ = try h.run(&.{ "init", target }, "", 0);
    try equal(before, try h.effects());
}
fn doctor(h: *Harness) !void {
    const before = try h.effects();
    const r = try h.invoke(&.{"doctor"}, "");
    switch (r.term) {
        .exited => |c| if (c != 0 and c != 1) return error.DoctorExit,
        else => return error.DoctorExit,
    }
    try contains(r.stdout, "Rex");
    try equal(before, try h.effects());
}
fn extract(h: *Harness, message: []const u8) !void {
    const row = try std.json.Stringify.valueAlloc(h.a, .{ .timestamp = "2026-11-16T12:00:00Z", .message = .{ .role = "user", .content = message } }, .{});
    try h.write("sessions/audit.jsonl", try std.fmt.allocPrint(h.a, "{s}\n", .{row}));
    const r = try h.run(&.{ "plugin", "run", "session_learning", "extract", "--since", "2026-11-16T00:00:00Z", "--until", "2026-11-17T00:00:00Z", "--pi-root", try h.path("sessions"), "--out", try h.path("output/extract") }, "", 0);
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
    _ = try h.run(&.{ "plugin", "run", "spring_cleaning", "inventory", "--help" }, "", 0);
    const before = try h.effects();
    const r = try h.run(&.{ "plugin", "run", "spring_cleaning", "inventory", "--section", "credentials" }, "", 0);
    if (std.mem.indexOf(u8, r.stdout, token) != null) return error.CredentialDisclosure;
    try contains(r.stdout, "fingerprint");
    try equal(before, try h.effects());
}
fn duration(h: *Harness) !void {
    _ = try h.run(&.{ "plugin", "run", "spring_cleaning", "inventory", "--help" }, "", 0);
    const before = try h.effects();
    const r = try h.invoke(&.{ "plugin", "run", "spring_cleaning", "inventory", "--section", "credentials", "--since", ".5ns.5ns" }, "");
    switch (r.term) {
        .exited => |c| if (c != 0 and c != 2) return error.DurationExit,
        else => return error.DurationExit,
    }
    try equal(before, try h.effects());
}

fn startManager(h: *Harness) !void {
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
    try h.config("unknown");
    try contains((try h.run(&.{"start"}, "", 1)).stderr, "terminal.backend must be rex");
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
    const extra_pane = try std.mem.replaceOwned(u8, h.a, original_tab, "{\"block_id\":\"block:1\"", "{\"block_id\":\"block:extra\"},{\"block_id\":\"block:1\"");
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
    _ = try h.read("state/manager.json");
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
    _ = try h.run(&.{ "watch", "--checks", "2", "--interval", "0" }, "", 0);
    try std.testing.expect(std.mem.indexOf(u8, (try h.run(&.{"events"}, "", 0)).stdout, "deputy-gone") == null);
    _ = try h.run(&.{ "watch", "--checks", "2", "--interval", "0" }, "", 0);
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, (try h.run(&.{"events"}, "", 0)).stdout, "deputy-gone"));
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
    try h.write("output/ledger.json",
        \\[ {"id":"review","status":"in_progress","assignee":"jeeves-alpha","labels":["jeeves:ready","jeeves:needs-review"]},
        \\  {"id":"decision","status":"in_progress","assignee":"jeeves","labels":["jeeves:needs-you"]},
        \\  {"id":"done","status":"closed","assignee":"jeeves"},
        \\  {"id":"blocked","status":"blocked","assignee":"jeeves"},
        \\  {"id":"unrelated","status":"in_progress","assignee":"other"} ]
    );
    try equal("{\"phase\":\"idle\"}\n", (try h.run(&.{"watchdog"}, "", 0)).stdout);
}
fn validatedWatchdog(h: *Harness, previous_delivery: bool) !void {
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
            try equal("plan", argValue(argv, "--permission-mode") orelse return error.WatchdogHasEditTools);
            const prompt = argv[argv.len - 1].string;
            const begin = (std.mem.lastIndexOf(u8, prompt, "```json\n") orelse return error.WatchdogPromptEnvelope) + "```json\n".len;
            const end = std.mem.indexOfPos(u8, prompt, begin, "\n```") orelse return error.WatchdogPromptEnvelope;
            const embedded = try json(h.a, prompt[begin..end]);
            try equal(id, embedded.object.get("run").?.string);
            try equal("launching", embedded.object.get("phase").?.string);
            const keys = embedded.object.get("tasks").?.array.items[0].object.get("already_alerted").?.array.items;
            if (keys.len != @intFromBool(previous_delivery)) return error.WrongWatchdogHistory;
            if (previous_delivery) {
                try equal("abc123", keys[0].object.get("revision").?.string);
                try equal("over-engineering", keys[0].object.get("category").?.string);
            }
            for ([_][]const u8{ "stall-or-drift", "only one caller", "simpler alternative", "under-specified-major-call", "exact missing decision", "receipt format", "trust boundary", "commit/diff hunk", "decisions.md", "active intercom question", "new revision or category", "never the worker", "Read only" }) |rule| try contains(prompt, rule);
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
    try equal("{\"phase\":\"idle\"}\n", (try h.run(&.{"watchdog"}, "", 0)).stdout);
    try h.write("state/progress.json", "[{\"id\":\"work.1\",\"last_change\":0}]");
    try validatedWatchdog(h, false);
    const first = try json(h.a, try h.read("state/watchdog.json"));
    const selected = first.object.get("tasks").?.array.items;
    if (selected.len != 1) return error.WatchdogParkedWork;
    try equal("work.1", selected[0].object.get("id").?.string);
    try equal("stalled", selected[0].object.get("suspect").?.string);
    _ = try h.run(&.{ "watchdog", "reviewed", first.object.get("run").?.string, "work.1", "-" }, "", 0);
    const facts = try json(h.a, try h.read("state/progress.json"));
    try equal("-", facts.array.items[0].object.get("reviewed_revision").?.string);
    try h.write("state/intercom/inbox.jsonl",
        \\{"event":"message","from":"Jeeves watchdog","text":"watchdog work.1 abc123 over-engineering\ncore.zig: inline the only caller."}
        \\{"event":"message","from":"worker","text":"watchdog work.1 def456 stall-or-drift"}
        \\{"event":"message","from":"Jeeves watchdog","text":"watchdog other abc123 stall-or-drift"}
    );
    try validatedWatchdog(h, true);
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
    _ = try h.run(&.{ "plugin", "run", "spring_cleaning", "inventory", "--help" }, "", 0);
    const before = try h.effects();
    for ([_][]const u8{ "skills", "mcp_servers", "processes", "other", "credentials" }) |section| {
        const report = try json(h.a, (try h.run(&.{ "plugin", "run", "spring_cleaning", "inventory", "--section", section }, "", 0)).stdout);
        if (report.object.get("sections").?.object.get(section).?.array.items.len == 0) return error.UnexercisedSpringSection;
    }
    const all = try h.run(&.{ "plugin", "run", "spring_cleaning", "inventory" }, "", 0);
    const report = try json(h.a, all.stdout);
    if (report.object.get("sections").?.object.count() != 5) return error.SpringAllSections;
    if (std.mem.indexOf(u8, all.stdout, "ghp_Ab7QAb7QAb7QAb7QAb7QAb7Q") != null) return error.CredentialDisclosure;
    try equal(before, try h.effects());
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
    return if (std.mem.eql(u8, program, "claude")) "claude-opus-5-6" else "openai/gpt-6.2-sol";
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
fn workerArgs(h: *Harness, label: []const u8) ![]const Value {
    const pane = try launchArgs(h, label);
    const argv = try h.a.alloc([]const u8, pane.len);
    for (pane, 0..) |arg, n| argv[n] = arg.string;
    for (argv, 0..) |arg, n| {
        if (!std.mem.eql(u8, arg, "--")) continue;
        const result = try std.process.run(h.a, h.io, .{ .argv = argv[n + 1 ..], .environ_map = &h.env });
        if (result.term != .exited or result.term.exited != 0) {
            std.debug.print("worker exec: {s}\n", .{result.stderr});
            return error.WorkerClaimFailed;
        }
        return (try json(h.a, result.stdout)).array.items;
    }
    return error.MissingPaneCommand;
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
fn validateRun(h: *Harness, run_: Value, argv: []const Value, program: []const u8, model: []const u8, thinking: []const u8) !void {
    const id = run_.object.get("run").?.string;
    if (id.len != 12) return error.AgentRunFormat;
    for (id) |c| if (!std.ascii.isDigit(c) and !(c >= 'a' and c <= 'f')) return error.AgentRunFormat;
    try equal(program, run_.object.get("agent").?.object.get("program").?.string);
    const stored_model = run_.object.get("agent").?.object.get("model");
    try equal(model, if (stored_model) |m| m.string else "");
    const stored_thinking = run_.object.get("agent").?.object.get("thinking");
    try equal(thinking, if (stored_thinking) |t| t.string else "");
    const session = run_.object.get("agent_session_id").?.string;
    const seed = try std.fmt.allocPrint(h.a, "jeeves-watchdog-{s}", .{id});
    // Independent Go contract: SHA256(seed), UUID version 4 and RFC variant bits.
    try equal(try derivedSession(h, program, seed), session);
    try equal(session, argValue(argv, "--session-id") orelse return error.MissingAgentSession);
    const prompt = argv[argv.len - 1].string;
    const begin = (std.mem.lastIndexOf(u8, prompt, "```json\n") orelse return error.AgentPromptEnvelope) + "```json\n".len;
    const end = std.mem.indexOfPos(u8, prompt, begin, "\n```") orelse return error.AgentPromptEnvelope;
    const embedded = try json(h.a, prompt[begin..end]);
    try equal(id, embedded.object.get("run").?.string);
    try equal(session, embedded.object.get("agent_session_id").?.string);
    {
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
fn assertStartup(instructions: []const u8) !void {
    // These are delivered prompt contracts, not proof of live agent compliance.
    const begin = std.mem.indexOf(u8, instructions, "## Startup\n") orelse return error.MissingStartup;
    const end = std.mem.indexOfPos(u8, instructions, begin + 1, "\n## ") orelse return error.MissingStartupEnd;
    const startup = instructions[begin..end];
    for ([_][]const u8{
        "watch --home ",
        "events --follow --home ",
        "worker list --home ",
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
    try equal((try json(h.a, try h.read("state/manager.json"))).object.get("agent_session_id").?.string, argValue(manager, "--session-id") orelse return error.MissingAgentSession);
    const instructions = argValue(manager, "--append-system-prompt") orelse return error.MissingManagerInstructions;
    try assertStartup(instructions);
    try contains(instructions, "rex skill show");
    try contains(instructions, "--session NAME");
    try contains(instructions, "projects/jeeves/handoff.md");
    try contains(instructions, "Triage inbox requests in that turn too.");
    try assertDeputyUpdateProtocol(instructions);
    try contains(instructions, "Never repeat a deputy's updates.");
    const brief = (try h.run(&.{ "prompt", "show", "worker-brief" }, "", 0)).stdout;
    const quote = if (std.mem.indexOfScalar(u8, worker_model_value, ' ') != null) "'" else "";
    const model_fragment = if (worker_model_value.len == 0) "" else try std.fmt.allocPrint(h.a, " --model {s}{s}{s}", .{ quote, worker_model_value, quote });
    const thinking_fragment = if (worker_thinking_value.len == 0) "" else try std.fmt.allocPrint(h.a, " {s} {s}", .{ thinkingFlag(worker), worker_thinking_value });
    try contains(brief, "worker launch --name");
    try contains(brief, "Never open a Jeeves board, and never pass `--open` or `--background`.");
    {
        const text = instructions;
        if (std.mem.eql(u8, worker, "claude")) {
            try contains(text, "'[unique-worker-session-uuid]'");
            try contains(text, "JEEVES_WORKER_PID");
            try contains(text, "--append-system-prompt");
            try contains(text, "worker attach");
            if (worker_model_value.len != 0) try contains(text, model_fragment);
            if (worker_thinking_value.len != 0) try contains(text, thinking_fragment);
        } else {
            try contains(text, "--extension");
            try contains(text, model_fragment);
            try contains(text, thinking_fragment);
        }
    }
    _ = try h.run(&.{ "new", "Role interview", "--no-project" }, "", 0);
    const interview_ = try launchArgs(h, "Jeeves intake: Role interview");
    try assertAgent(h, interview_, "claude", manager_model_value, manager_thinking_value);
    if (argValue(interview_, "--append-system-prompt") != null) return error.InterviewManagerAuthority;
    try h.write("output/ledger.json", "[{\"id\":\"epic\",\"issue_type\":\"epic\"},{\"id\":\"work.1\",\"status\":\"in_progress\",\"assignee\":\"jeeves\"}]");
    _ = try h.run(&.{ "deputy", "alpha", "epic" }, "", 0);
    const deputy_args = try launchArgs(h, "Jeeves deputy: alpha");
    try assertAgent(h, deputy_args, "claude", deputy_model_value, deputy_thinking_value);
    try equal((try json(h.a, try h.read("state/deputies/alpha/manager.json"))).object.get("agent_session_id").?.string, argValue(deputy_args, "--session-id") orelse return error.MissingAgentSession);
    const deputy_instructions = argValue(deputy_args, "--append-system-prompt") orelse return error.MissingManagerInstructions;
    try assertStartup(deputy_instructions);
    try contains(deputy_instructions, "projects/jeeves/handoff-alpha.md");
    try contains(deputy_instructions, "Leave inbox triage to the main manager.");
    try assertDeputyUpdateProtocol(deputy_instructions);
    try contains(deputy_instructions, "For a decision in your own projects, open a decision board yourself.");
    // A cockpit reply is an operator instruction. For local work, no manager asks again in chat.
    for ([_][]const u8{ instructions, deputy_instructions }) |protocol| {
        for ([_][]const u8{ "## Operator instructions from the cockpit", "in chat to confirm what the cockpit instruction already says.", "Edit, move or remove the local files and directories that it names.", "Close or accept tasks, and stop workers.", "does not include an outside or high-risk action unless it names that action.", "lets you edit guard or permission policy. Only", "Ask about that point only, and continue with the rest.", "A reply with a receipt in `report pending` came from the cockpit." }) |rule| try contains(protocol, rule);
        for ([_][]const u8{ "A saved reply does not", "not proof of operator identity", "This records review" }) |old| if (std.mem.indexOf(u8, protocol, old) != null) return error.ManagerRefusesCockpitReply;
    }
    try contains(instructions, "Do not send the instruction back to chat for a second confirmation.");
    try contains(instructions, "The acknowledgment records that you handled the receipt.");
    try contains(deputy_instructions, "Then follow it as an operator instruction from the cockpit.");
    for ([_][]const u8{ instructions, deputy_instructions }) |protocol| {
        for ([_][]const u8{ "`stall-or-drift`: inspect", "`over-engineering`: within the approved scope", "`under-specified-major-call`", "projects/<project>/decisions.md", "park only that task with `jeeves:needs-you`" }) |rule| try contains(protocol, rule);
        // Decision boards: one filtered tab for each decision, opened by the coordinator only.
        for ([_][]const u8{
            " for a decision\n\nWhen you need ",                            "unread <project> --needs-you --task <id> --open --home",           "tasks --task <id> --open --home",                   "tasks --project <project> --needs-you --open --home", "`NEEDS YOU:` entry that names the full Beads ID", "Each decision gets its own tab",       "run one command for each decision. Add `--background`", "Never open an unfiltered `unread` or `tasks` board", "Workers never open boards", "open a decision board for the operator",
            // One entry in one tab, and a board reply that marks its entry read.
            "note <project> --open --home",                                 "prints its `Entry ID` and opens a tab that shows only that entry", "unread <project> --entry <entry-id> --open --home", "so it needs no `--decisions`",                        "do not write the entry again",                    "That reply also marks the entry read",
            "`Jeeves: demo · decision 0123abcd`",
            "An entry that gets a reply or moves to ## Log gets a new ID.",
        }) |rule| try contains(protocol, rule);
    }
    // Only the main manager reviews receipts, so only its prompt explains where a replied entry is.
    for ([_][]const u8{ "A reply from a board marks its unread entry read in the same update.", "Find it under `log` in", "Do not move the entry back to ## Unread." }) |rule| {
        try contains(instructions, rule);
        if (std.mem.indexOf(u8, deputy_instructions, rule) != null) return error.DeputyReviewsReceipts;
    }
    try contains(deputy_instructions, "Do not send update notes to the main manager.");
    try h.write("state/progress.json", "[{\"id\":\"work.1\",\"last_change\":0}]");
    const watchdog = try json(h.a, (try h.run(&.{"watchdog"}, "", 0)).stdout);
    const watchdog_args = try launchArgs(h, "Jeeves watchdog");
    try assertAgent(h, watchdog_args, watchdog_program, watchdog_model_value, watchdog_thinking_value);
    try validateRun(h, watchdog, watchdog_args, watchdog_program, watchdog_model_value, watchdog_thinking_value);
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
// Snapshot capability flags only: names, session IDs and prompts vary per run.
fn profiles(comptime program: []const u8) fn (*Harness) anyerror!void {
    return struct {
        fn run(h: *Harness) !void {
            var cfg = try json(h.a, try h.read("home/config/jeeves.json"));
            const agent = .{ .program = program };
            try cfg.object.put(h.a, "agents", try json(h.a, try std.json.Stringify.valueAlloc(h.a, .{ .manager = agent, .worker = agent }, .{})));
            try h.write("home/config/jeeves.json", try std.json.Stringify.valueAlloc(h.a, cfg, .{}));
            _ = try h.run(&.{"start"}, "", 0);
            try h.write("output/ledger.json", "[{\"id\":\"work.1\",\"status\":\"in_progress\",\"assignee\":\"jeeves\"}]");
            try h.write("state/progress.json", "[{\"id\":\"work.1\",\"last_change\":0}]");
            _ = try h.run(&.{"watchdog"}, "", 0);
            try h.write("output/brief.md", "Edit.");
            _ = try h.run(&.{ "worker", "launch", "--name", "editor", "--task", "work.1", "--cwd", try h.path("output"), "--brief", try h.path("output/brief.md") }, "", 0);
            const expected = if (std.mem.eql(u8, program, "agy")) [3][]const u8{ "--mode auto", "--mode plan", "--mode auto" } else if (std.mem.eql(u8, program, "pi")) [3][]const u8{ "", "--no-mcp --tools read,grep,find,ls,jeeves_list,jeeves_send,jeeves_ask,jeeves_reply", "" } else [3][]const u8{ "", "--permission-mode plan", "" };
            for ([_][]const u8{ "Jeeves agent", "Jeeves watchdog", "editor" }, expected) |label, snapshot| {
                const args = if (std.mem.eql(u8, label, "editor")) try workerArgs(h, label) else try launchArgs(h, label);
                var flags: std.array_list.Managed([]const u8) = .init(h.a);
                for (args, 0..) |arg, n| {
                    if (std.mem.eql(u8, arg.string, "--no-mcp")) try flags.append(arg.string);
                    for ([_][]const u8{ "--permission-mode", "--tools", "--mode" }) |flag| {
                        if (std.mem.eql(u8, arg.string, flag)) try flags.appendSlice(&.{ flag, args[n + 1].string });
                    }
                }
                try equal(snapshot, try std.mem.join(h.a, " ", flags.items));
            }
        }
    }.run;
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
        .{ .agents = "{\"deputy\":{\"program\":\"other\"}}", .message = "unsupported agents.deputy.program \"other\": supported deputies are pi, claude and agy" },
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
    for ([_][]const u8{ "other", "claude" }, [_][]const u8{ "pi", "other" }, [_][]const u8{ "unsupported agents.manager.program \"other\": supported managers are pi, claude and agy", "unsupported agents.worker.program \"other\": supported workers are pi, claude and agy" }) |manager, worker, message| {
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
    const r = try h.run(&.{ "plugin", "run", "session_learning", "extract", "--since", "2026-11-16T00:00:00Z", "--until", "2026-11-17T00:00:00Z", "--pi-root", try h.path("sessions"), "--out", try h.path("output/review") }, "", 0);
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
    _ = try h.run(&.{ "plugin", "run", "session_learning", "extract", "--since", "2026-11-16T00:00:00Z", "--until", "2026-11-17T00:00:00Z", "--pi-root", try h.path("sessions"), "--out", try h.path("output/review") }, "", 1);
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
            const result = try h.run(&.{ "plugin", "run", "session_learning", "extract", "--since", "2026-11-16T00:00:00Z", "--until", "2026-11-17T00:00:00Z", flag, try h.path(root), "--out", try h.path("output/review") }, "", 0);
            try contains(result.stdout, "\"pending_review\":1");
            const inventory = try h.read("output/review/inventory.json");
            if (baseline) |expected| try equal(expected, inventory) else baseline = inventory;
            for ([_][]const u8{ "workspace", "workspace-link" }) |excluded| {
                const skipped = try h.run(&.{ "plugin", "run", "session_learning", "extract", "--since", "2026-11-16T00:00:00Z", "--until", "2026-11-17T00:00:00Z", flag, try h.path(root), "--out", try h.path("output/excluded"), "--exclude-cwd", try h.path(excluded) }, "", 0);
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
fn reviewerLifecycle(h: *Harness) !void {
    const cwd = try h.path("repositories/atlas");
    const reference = try h.path("home/projects/atlas");
    const docs = try h.path("docs");
    try Dir.cwd().createDirPath(h.io, docs);
    const brief = try h.path("packets/atlas/brief.md");
    try Dir.cwd().createDirPath(h.io, cwd);
    try Dir.cwd().createDirPath(h.io, reference);
    try h.write("packets/atlas/brief.md", "review packet");
    try Dir.cwd().symLink(h.io, reference, try h.path("reference-link"), .{});
    try Dir.cwd().symLink(h.io, try h.path("state"), try h.path("state-link"), .{});
    const base = &[_][]const u8{ "worker", "launch", "--name", "review", "--task", "epic", "--cwd", cwd, "--brief", brief };
    const review = &[_][]const u8{ "--role", "reviewer", "--add-dir", try h.path("reference-link") };
    for ([_][]const []const u8{ &.{ "--add-dir", reference }, &.{ "--role", "other" }, &.{ "--role", "reviewer", "--add-dir", reference, "--prompt=" } }) |flags| {
        _ = try h.run(try std.mem.concat(h.a, []const u8, &.{ base, flags }), "", 2);
    }
    for ([_][]const u8{ "/", h.root, try h.path("state-link"), try h.path("home") }) |bad| {
        const denied = try h.run(try std.mem.concat(h.a, []const u8, &.{ base, &.{ "--role", "reviewer", "--add-dir", bad } }), "", 1);
        try contains(denied.stderr, "unsafe reviewer directory");
    }
    if (Dir.cwd().access(h.io, try h.path("state/workers.lock"), .{})) return error.InvalidReviewCreatedState else |_| {}
    try startManager(h);
    _ = try h.run(try std.mem.concat(h.a, []const u8, &.{ base, &.{ "--name", "editor" } }), "", 0);
    const sibling = try h.path("repositories/atlas-review");
    try Dir.cwd().createDirPath(h.io, sibling);
    try contains((try h.run(try std.mem.concat(h.a, []const u8, &.{ base, review }), "", 1)).stderr, "editing worker editor");
    for ([_][]const u8{ "claude", "agy", "pi" }) |program| {
        var cfg = try json(h.a, try h.read("home/config/jeeves.json"));
        try cfg.object.put(h.a, "agents", try json(h.a, try std.json.Stringify.valueAlloc(h.a, .{ .worker = .{ .program = "pi" }, .reviewer = .{ .program = program } }, .{})));
        try h.write("home/config/jeeves.json", try std.json.Stringify.valueAlloc(h.a, cfg, .{}));
        try h.env.put("JEEVES_DEPUTY", "alpha");
        if (std.mem.eql(u8, program, "agy")) {
            const rendered = (try h.run(&.{ "prompt", "show", "reviewer-brief" }, "", 0)).stdout;
            for ([_][]const u8{ "Owner: Jeeves-alpha", "Reviewer host: agy", "/usr/bin/env -u JEEVES_HOST", "--home", try h.path("home"), "events --wait", "WaitMsBeforeAsync: 500", "Never open a Jeeves board" }) |needle| try contains(rendered, needle);
        }
        const id = try std.mem.concat(h.a, u8, &.{ "review-", program });
        const many = std.mem.eql(u8, program, "claude");
        const none = std.mem.eql(u8, program, "pi");
        const flags: []const []const u8 = if (none) &.{ "--role", "reviewer" } else if (many) try std.mem.concat(h.a, []const u8, &.{ review, &.{ "--add-dir", cwd, "--add-dir", reference, "--add-dir", docs } }) else review;
        const expected: []const []const u8 = if (none) &.{} else if (many) &.{ reference, docs } else &.{reference};
        const auto_id = try std.mem.concat(h.a, u8, &.{ "auto-", program });
        const auto_args = try std.mem.concat(h.a, []const u8, &.{ base, flags, &.{ "--name", auto_id, "--cwd", sibling } });
        const writable = (try json(h.a, (try h.run(auto_args, "", 0)).stdout)).object;
        if (writable.get("read_only").?.bool) return error.ReviewerUnexpectedlyReadOnly;
        const auto_argv = try workerArgs(h, auto_id);
        if (std.mem.eql(u8, program, "claude")) {
            try equal("auto", argValue(auto_argv, "--permission-mode").?);
        } else if (std.mem.eql(u8, program, "pi")) {
            for (auto_argv) |arg| {
                if (std.mem.eql(u8, arg.string, "--tools") or std.mem.eql(u8, arg.string, "--no-mcp")) return error.RestrictedPiReviewer;
            }
        } else {
            try equal("auto", argValue(auto_argv, "--mode").?);
        }
        const rules_text = if (std.mem.eql(u8, program, "agy")) try h.read("state/workers/agy/auto-agy/AGENTS.md") else argValue(auto_argv, "--append-system-prompt").?;
        try contains(rules_text, "Review first without edits");
        try contains(rules_text, "coordinator explicitly approves");
        try h.write("rex-mode", "idle-shell");
        _ = try h.run(&.{ "worker", "stop", auto_id }, "", 0);
        try h.write("rex-mode", "");

        const args = try std.mem.concat(h.a, []const u8, &.{ base, flags, &.{ "--name", id, "--read-only" } });
        const rec = (try json(h.a, (try h.run(args, "", 0)).stdout)).object;
        try equal("launched", rec.get("phase").?.string);
        const extras = rec.get("extra_dirs").?.array.items;
        if (extras.len != expected.len) return error.ReviewDirectoryCount;
        for (extras, expected) |actual, dir| try equal(dir, actual.string);
        try equal("reviewer", rec.get("role").?.string);
        try equal("Jeeves-alpha", rec.get("coordinator").?.string);
        if (!rec.get("read_only").?.bool) return error.ReviewerNotReadOnly;
        const argv = try workerArgs(h, id);
        if (std.mem.eql(u8, program, "agy")) {
            try equal("plan", argValue(argv, "--mode").?);
            const rules = try h.read("state/workers/agy/review-agy/AGENTS.md");
            try contains(rules, "Project reviewer");
            try contains(rules, "events --wait");
        } else {
            try contains(argValue(argv, "--append-system-prompt").?, "Project reviewer");
            if (std.mem.eql(u8, program, "claude")) {
                try equal("plan", argValue(argv, "--permission-mode").?);
            } else {
                try equal("read,grep,find,ls,jeeves_list,jeeves_send,jeeves_ask,jeeves_reply", argValue(argv, "--tools").?);
                for ([_][]const u8{"--no-mcp"}) |token| {
                    for (argv) |arg| {
                        if (std.mem.eql(u8, arg.string, token)) break;
                    } else return error.MissingReviewerArg;
                }
            }
        }
        if (!std.mem.eql(u8, program, "pi")) {
            const host_dirs: []const []const u8 = if (std.mem.eql(u8, program, "agy"))
                &.{ cwd, try h.path("state/workers/agy/review-agy"), try h.path("home"), try h.path("state") }
            else
                &.{std.fs.path.dirname(brief).?};
            const grants = try std.mem.concat(h.a, []const u8, &.{ expected, host_dirs });
            var count: usize = 0;
            for (argv) |arg| {
                if (std.mem.eql(u8, arg.string, "--add-dir")) count += 1;
            }
            if (count != grants.len) return error.ReviewGrantCount;
            for (grants) |dir| {
                for (argv[1..], argv[0 .. argv.len - 1]) |arg, prev| {
                    if (std.mem.eql(u8, prev.string, "--add-dir") and std.mem.eql(u8, arg.string, dir)) break;
                } else return error.MissingReviewDirectory;
            }
        }
        try h.env.put("JEEVES_DEPUTY", "");
        try contains((try h.run(try std.mem.concat(h.a, []const u8, &.{ base, review, &.{"--read-only"} }), "", 1)).stderr, "owned by Jeeves-alpha");
        const rows = (try json(h.a, (try h.run(&.{ "worker", "list", "--json" }, "", 0)).stdout)).object.get("workers").?.array.items;
        if (rows.len != 2) return error.WorkerListCount;
        try equal(try std.json.Stringify.valueAlloc(h.a, expected, .{}), try std.json.Stringify.valueAlloc(h.a, rows[1].object.get("extra_dirs").?, .{}));
        try equal("reviewer", rows[1].object.get("role").?.string);
        try h.write("rex-mode", "idle-shell");
        _ = try h.run(&.{ "worker", "stop", id }, "", 0);
        try h.write("rex-mode", "");
        try equal("running", (try json(h.a, (try h.run(&.{ "worker", "list", "--json" }, "", 0)).stdout)).object.get("workers").?.array.items[0].object.get("live").?.string);
    }
    try h.write("state/workers/runs/pending.json", try std.json.Stringify.valueAlloc(h.a, .{ .name = "pending", .task_id = "pending.1", .nonce = "unclaimed", .phase = "launching", .role = "reviewer", .cwd = cwd, .coordinator = "owner", .terminal = try json(h.a, try h.read("state/terminal.json")) }, .{}));
    try contains((try h.run(try std.mem.concat(h.a, []const u8, &.{ base, review, &.{"--read-only"} }), "", 1)).stderr, "reviewer pending owned by owner");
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
    const saved = try json(h.a, try h.read("state/workers/runs/worker-a.json"));
    for ([_][]const u8{ "command_started_at", "dispatch_started_at", "dispatch_finished_at", "command_finished_at", "receipt_published_at", "dispatch_elapsed_ms", "elapsed_ms" }) |field| {
        const observed = launched.object.get(field) orelse return error.MissingLaunchTiming;
        if (observed == .null or !std.meta.eql(observed, saved.object.get(field).?)) return error.InvalidLaunchTiming;
    }
    if (launched.object.get("dispatch_elapsed_ms").?.integer > launched.object.get("elapsed_ms").?.integer) return error.InvalidDispatchDuration;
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
    const inspection = try workerArgs(h, "Review storage tests");
    try equal("plan", argValue(inspection, "--permission-mode").?);
    try contains(argValue(inspection, "--append-system-prompt").?, "intercom send");
    try equal(project_id, ro.object.get("session_id").?.string);
    try equal("Review storage tests", ro.object.get("title").?.string);
    const transport = try json(h.a, try h.read("output/rex-state.json"));
    try equal("Review storage tests", transport.object.get("windows").?.array.items[2].object.get("label").?.string);
    const listed = try json(h.a, (try h.run(&.{ "worker", "list", "--json" }, "", 0)).stdout);
    if (listed.object.get("workers").?.array.items.len != 2) return error.WorkerListCount;
    try equal("running", listed.object.get("workers").?.array.items[0].object.get("live").?.string);
    try contains((try h.run(&.{ "worker", "list" }, "", 0)).stdout, "worker-a");
    const before_stop = try h.read("state/workers/runs/worker-a.json");
    const start_view = "{\"revision\":35,\"session_id\":\"session:2\",\"windows\":[{\"label\":\"worker-a\",\"window_id\":\"window:2\",\"layers\":";
    const shell = "{\"block_id\":\"block:2\",\"creator_name\":\"com.superlogical.terminal\",\"flavor\":\"com.superlogical.terminal.shell\",\"host_id\":\"local\"}";
    for ([_][]const u8{
        start_view ++ "{}}]}",
        start_view ++ "[{}]}]}",
        start_view ++ "[{\"blocks\":{}}]}]}",
        start_view ++ "[{\"blocks\":[" ++ shell ++ "," ++ shell ++ "]}]}]}",
        start_view ++ "[{\"blocks\":[" ++ shell ++ "]},{\"blocks\":[{\"block_id\":\"board\",\"creator_name\":\"org.jeeves.cockpit\",\"flavor\":\"org.jeeves.cockpit.board\"}]}]}]}",
        "{\"revision\":35,\"session_id\":\"session:2\",\"windows\":[],\"windows\":[]}",
    }) |view| {
        try h.write("snapshot.json", view);
        _ = try h.run(&.{ "worker", "stop", "worker-a" }, "", 1);
        try equal(before_stop, try h.read("state/workers/runs/worker-a.json"));
    }
    try Dir.cwd().deleteFile(h.io, try h.path("snapshot.json"));
    try h.write("rex-mode", "detached");
    const saved_state = try h.read("output/rex-state.json");
    try h.write("output/rex-state.json", try std.mem.replaceOwned(u8, h.a, saved_state, "block:2", "block:moved"));
    _ = try h.run(&.{ "worker", "stop", "worker-a" }, "", 1);
    try equal(before_stop, try h.read("state/workers/runs/worker-a.json"));
    try h.write("output/rex-state.json", saved_state);
    try h.write("rex-mode", "split-on-close");
    try contains((try h.run(&.{ "worker", "stop", "worker-a" }, "", 1)).stderr, "tab changed during close");
    try contains(try h.read("output/rex-state.json"), "neighbor");
    try equal(before_stop, try h.read("state/workers/runs/worker-a.json"));
    try h.write("output/rex-state.json", saved_state);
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

    // Review has one tab. Rex omits windows on the post-close read.
    try h.write("rex-mode", "idle-shell");
    const last = try json(h.a, (try h.run(&.{ "worker", "stop", "worker-b" }, "", 0)).stdout);
    if (!last.object.get("tab_closed").?.bool or try windowCount(h) != 2) return error.LastWorkerTabNotClosed;
    try std.testing.expectError(error.FileNotFound, h.read("state/workers/runs/worker-b.json"));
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
}

fn expectAgyAuto(args: []const Value) !void {
    try equal("auto", argValue(args, "--mode") orelse return error.MissingAgyMode);
    for (args) |arg| if (std.mem.eql(u8, arg.string, "--dangerously-skip-permissions")) return error.AgyPermissionsBypassed;
}

fn piManagerAndDeputy(h: *Harness) !void {
    var cfg = try json(h.a, try h.read("home/config/jeeves.json"));
    try cfg.object.put(h.a, "agents", try json(h.a, "{\"manager\":{\"program\":\"pi\"}}"));
    try h.write("home/config/jeeves.json", try std.json.Stringify.valueAlloc(h.a, cfg, .{}));
    _ = try h.run(&.{"start"}, "", 0);
    const manager = try launchArgs(h, "Jeeves agent");
    const file = argValue(manager, "--extension") orelse return error.MissingExtension;
    try equal((try h.run(&.{ "skill", "show", "jeeves-pi" }, "", 0)).stdout, try Dir.cwd().readFileAlloc(h.io, file, h.a, .limited(65536)));
    try contains(argValue(manager, "--append-system-prompt") orelse return error.MissingManagerInstructions, "jeeves_list");
    _ = try h.run(&.{ "new", "Pi topic", "--no-project" }, "", 0);
    const intake_args = try launchArgs(h, "Jeeves intake: Pi topic");
    try equal(file, argValue(intake_args, "--extension") orelse return error.MissingExtension);
    if (argValue(intake_args, "--append-system-prompt") != null) return error.InterviewManagerAuthority;
    try h.write("output/ledger.json", "[{\"id\":\"epic\",\"issue_type\":\"epic\"}]");
    _ = try h.run(&.{ "deputy", "alpha", "epic" }, "", 0);
    const deputy = try launchArgs(h, "Jeeves deputy: alpha");
    try equal(file, argValue(deputy, "--extension") orelse return error.MissingExtension);
    try contains(argValue(deputy, "--append-system-prompt") orelse return error.MissingManagerInstructions, "handoff-alpha.md");
    {
        try h.env.put("JEEVES_DEPUTY", "alpha");
        defer _ = h.env.swapRemove("JEEVES_DEPUTY");
        const before = try h.read("output/ledger.json");
        try contains((try h.run(&.{"restart"}, "", 1)).stderr, "handoff-alpha.md");
        try h.write("home/projects/jeeves/handoff-alpha.md", "alpha\n");
        try contains((try h.run(&.{"restart"}, "", 1)).stderr, "commit");
        try h.write("committed-handoff", "alpha\n");
        const deputy_exe = try h.path("deputy/pi");
        try Dir.cwd().createDirPath(h.io, std.fs.path.dirname(deputy_exe).?);
        try Dir.cwd().symLink(h.io, "/bin/sleep", deputy_exe, .{});
        const deputy_pid = try stopStandin(h, deputy_exe);
        defer std.posix.kill(deputy_pid, .KILL) catch {};
        try h.write("rex-mode", "pi");
        try h.write("rex-foreground-pid", try std.fmt.allocPrint(h.a, "{d}", .{deputy_pid}));
        const request = try std.process.run(h.a, h.io, .{ .argv = &.{ h.binary, "restart" }, .environ_map = &h.env, .cwd = .{ .path = try h.path("home") } });
        try contains(request.stdout, "helper_pid");
        for (0..100) |_| {
            if (std.mem.indexOf(u8, try h.read("state/deputies/alpha/restart.json"), "replaced") != null) break;
            try std.Io.sleep(h.io, .fromMilliseconds(100), .awake);
        } else return error.DeputyRestartFailed;
        try equal(before, try h.read("output/ledger.json"));
    }
    try closeDeputyFixture(h);
    _ = try h.run(&.{ "release", "alpha" }, "", 0);

    const standin = try h.path("standin/pi");
    try Dir.cwd().createDirPath(h.io, std.fs.path.dirname(standin).?);
    try Dir.cwd().symLink(h.io, "/bin/sleep", standin, .{});
    const pid = try stopStandin(h, standin);
    defer std.posix.kill(pid, .KILL) catch {};
    try h.write("rex-mode", "pi");
    try h.write("rex-foreground-pid", try std.fmt.allocPrint(h.a, "{d}", .{pid}));
    try contains((try h.run(&.{ "status", "--json" }, "", 0)).stdout, "existing-unmanaged-pi");
    try h.write("home/projects/jeeves/handoff.md", "handoff\n");
    try h.write("committed-handoff", "handoff\n");
    // The harness normally kills a command's entire group on return. Here the
    // restart helper intentionally outlives the command and records its result.
    const launch = try std.process.run(h.a, h.io, .{ .argv = &.{ h.binary, "restart" }, .environ_map = &h.env, .cwd = .{ .path = try h.path("home") } });
    try contains(launch.stdout, "helper_pid");
    for (0..100) |_| {
        if (std.mem.indexOf(u8, try h.read("state/restart.json"), "replaced") != null) break;
        try std.Io.sleep(h.io, .fromMilliseconds(100), .awake);
    } else return error.RestartDidNotReplaceManager;
    const replacement = try stopStandin(h, standin);
    defer std.posix.kill(replacement, .KILL) catch {};
    try h.write("rex-foreground-pid", try std.fmt.allocPrint(h.a, "{d}", .{replacement}));
    try contains((try h.run(&.{"stop"}, "", 0)).stdout, "\"phase\":\"stopped\"");
}

fn agyManagerAndDeputy(h: *Harness) !void {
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
    for ([_][]const u8{ "jj --no-pager", "claim, launch intent and brief write in one turn", "Never replay a successful mutation", "in its own tool batch", "do not retry or elevate" }) |rule| try contains(manager_rules, rule);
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
    for ([_][]const u8{ manager_rules, deputy_rules }) |rules| {
        try contains(rules, "The conversation has been idle for 30m");
        try contains(rules, "end the turn without calling tools");
    }

    // Interview runs without manager rules dir.
    _ = try h.run(&.{ "new", "Agy topic", "--no-project" }, "", 0);
    const interview_args = try launchArgs(h, "Jeeves intake: Agy topic");
    try equal("gemini-4-neon", argValue(interview_args, "--model") orelse return error.MissingInterviewAgyModel);
    try expectAgyAuto(interview_args);
    try contains(try h.read("state/agy/intake/AGENTS.md"), "--home");
    for (interview_args) |arg| if (std.mem.eql(u8, arg.string, "--add-dir")) return error.InterviewLoadedManagerRules;

    // Worker launch writes compaction-safe worker intercom rules and executes the claimed agent.
    try Dir.cwd().createDirPath(h.io, try h.path("output/repo-agy"));
    try h.write("output/brief.md", "# Agy worker brief\n");
    const w = try json(h.a, (try h.run(&.{
        "worker",                      "launch",
        "--read-only",                 "--name",
        "agy-w1",                      "--task",
        "task.1",                      "--cwd",
        try h.path("output/repo-agy"), "--brief",
        try h.path("output/brief.md"),
    }, "", 0)).stdout);
    try equal("launched", w.object.get("phase").?.string);
    try equal("plan", argValue(try workerArgs(h, "agy-w1"), "--mode").?);
    const worker_rules = try h.read("state/workers/agy/agy-w1/AGENTS.md");
    try contains(worker_rules, "Read-only worker");
    try contains(worker_rules, "events --wait");
    try contains(worker_rules, "worker attach");
    const brief = (try h.run(&.{ "prompt", "show", "worker-brief" }, "", 0)).stdout;
    try contains(brief, "events --wait");
    try contains(brief, "worker attach");
    try contains(brief, "worker launch --name");

    try h.write("state/progress.json", "[{\"id\":\"task.1\",\"last_change\":0}]");
    _ = try h.run(&.{"watchdog"}, "", 0);
    try equal("plan", argValue(try launchArgs(h, "Jeeves watchdog"), "--mode").?);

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
    _ = try h.run(&.{ "intake", "--title", "From agy", "--brief", "Save this item.", "--no-project" }, "", 0);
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
        "plugin",                                    "run",                  "session_learning",
        "extract",                                   "--since",              "2026-11-16T00:00:00Z",
        "--until",                                   "2026-11-17T00:00:00Z", "--agy-root",
        try h.path(".gemini/antigravity-cli/brain"), "--out",                try h.path("output/agy-review"),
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

    // Inventory discovers agy skills, MCP servers, and redacted transcripts.
    const sc = try h.run(&.{ "plugin", "run", "spring_cleaning", "inventory" }, "", 0);
    if (std.mem.indexOf(u8, sc.stdout, secret) != null) return error.SpringCleanAgySecretLeaked;
    try contains(sc.stdout, "demo-agy");
    try contains(sc.stdout, "agy-demo");
    try contains(sc.stdout, "conv-agy-1");
}

const scenarios = [_]Scenario{
    .{ .name = "pi-manager-and-deputy", .run = piManagerAndDeputy },
    .{ .name = "agy-manager-and-deputy", .run = agyManagerAndDeputy },
    .{ .name = "agy-events-wait", .run = agyEventsWait },
    .{ .name = "agy-intake-provenance", .run = agyIntakeProvenance },
    .{ .name = "agy-extract-and-spring-clean", .run = agyExtractAndSpringClean },
    .{ .name = "project-reviewer", .run = reviewerLifecycle },
    .{ .name = "worker-lifecycle", .run = workerLifecycle },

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
    .{ .name = "init-missing-prerequisite", .run = initPrerequisites },
    .{ .name = "extract-private-review", .run = extractPrivateReview },
    .{ .name = "extract-symlink-roots", .run = extractSymlinkRoots },
    .{ .name = "remote-shell-quoting", .run = remoteQuoting },

    .{ .name = "rex-manager-lifecycle", .run = managerLifecycle },
    .{ .name = "rex-ambiguity-and-remote", .run = rexAmbiguity },
    .{ .name = "rex-uncertain-launch", .run = uncertainLaunch },
    .{ .name = "rex-closed-launch", .run = closedLaunch },
    .{ .name = "stop-manager", .run = stopManager },
    .{ .name = "new-interview-isolation", .run = interview },
    .{ .name = "deputy-release-lifecycle", .run = deputyLifecycle },
    .{ .name = "profiles-claude", .run = profiles("claude") },
    .{ .name = "profiles-pi", .run = profiles("pi") },
    .{ .name = "profiles-agy", .run = profiles("agy") },
    .{ .name = "watchdog-idle", .run = watchdogIdle },
    .{ .name = "watchdog-dispatch-replacement", .run = watchdogActive },
    .{ .name = "spring-populated-sections", .run = springSections },
    .{ .name = "reports-roundtrip", .run = reports },
    .{ .name = "skills-and-prompt", .run = skills },
    .{ .name = "skills-install-ownership", .run = skillInstall },
    .{ .name = "remote-fail-closed", .run = remote },
    .{ .name = "intake-project", .run = intake },
    .{ .name = "intake-drop", .run = intakeDrop },
    .{ .name = "intercom-contract-missing", .run = intercomRefusal },
    .{ .name = "deputy-main-only", .run = ownershipRefusals },
    .{ .name = "restart-handoff-refusal", .run = restartRefusal },
    .{ .name = "watch-empty-heartbeat", .run = watch },
    .{ .name = "maintenance-read-only", .run = inventories },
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

fn runAll(init: std.process.Init, args: []const []const u8) !void {
    if (args.len != 3) return error.Usage;
    const a = init.arena.allocator();
    const io = init.io;
    const helper = try Dir.cwd().realPathFileAlloc(io, args[0], a);
    const binary = try Dir.cwd().realPathFileAlloc(io, args[1], a);
    const packages = try Dir.cwd().realPathFileAlloc(io, args[2], a);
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
        var h = try Harness.init(a, io, root, binary, packages, helper);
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
