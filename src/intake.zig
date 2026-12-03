// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Runtime = @import("runtime.zig").Runtime;
const Instance = @import("instance.zig").Instance;
const instance = @import("instance.zig");
const state = @import("state.zig");
const start = @import("start.zig");

pub const Request = struct {
    track: bool = false,
    drive: bool = false,
    drop: bool = false,
    title: []const u8 = "",
    brief: []const u8 = "",
    words: []const u8 = "",
    project: []const u8 = "",
    topic: []const u8 = "",
    no_project: bool = false,
};
pub const Context = struct { caller_cwd: ?[]const u8 = null, origin: ?[]const []const u8 = null };
pub const Project = struct { path: []const u8 = "", inferred: bool = false };
pub fn space(cp: u21) bool {
    return (cp >= 9 and cp <= 13) or cp == 32 or cp == 0x85 or cp == 0xa0 or cp == 0x1680 or (cp >= 0x2000 and cp <= 0x200a) or cp == 0x2028 or cp == 0x2029 or cp == 0x202f or cp == 0x205f or cp == 0x3000;
}
pub fn trim(s: []const u8) []const u8 {
    var first: ?usize = null;
    var end: usize = 0;
    var at: usize = 0;
    while (at < s.len) {
        const len = std.unicode.utf8ByteSequenceLength(s[at]) catch 1;
        const next = @min(at + len, s.len);
        const cp = std.unicode.utf8Decode(s[at..next]) catch 0xfffd;
        if (!space(cp)) {
            if (first == null) first = at;
            end = next;
        }
        at = next;
    }
    return s[first orelse s.len .. @max(end, first orelse s.len)];
}
fn exists(r: *Runtime, path: []const u8) bool {
    std.Io.Dir.cwd().access(r.io, path, .{}) catch return false;
    return true;
}
pub fn project(r: *Runtime, req: Request, context: Context) !Project {
    if (req.no_project and req.project.len != 0) return r.usage("--project and --no-project are mutually exclusive", .{});
    if (req.no_project) return .{};
    const cwd = try std.process.currentPathAlloc(r.io, r.a);
    if (req.project.len != 0) return .{ .path = try instance.canonicalFuture(r, try instance.resolvePath(r, cwd, req.project)) };
    if (context.caller_cwd) |p| if (p.len == 0) return .{};
    var p = try instance.canonicalFuture(r, context.caller_cwd orelse cwd);
    const home = std.Io.Dir.cwd().realPathFileAlloc(r.io, r.env.get("HOME") orelse "", r.a) catch "";
    while (true) {
        const parent = std.fs.path.dirname(p) orelse return .{};
        if (std.mem.eql(u8, p, home) or std.mem.eql(u8, parent, p) or (home.len > p.len and std.mem.startsWith(u8, home, p) and home[p.len] == '/')) return .{};
        for ([_][]const u8{ ".jj", ".git" }) |marker| if (exists(r, try r.path(&.{ p, marker }))) {
            const base = std.fs.path.basename(p);
            if (std.mem.lastIndexOfScalar(u8, base, '.')) |dot| if (dot > 0) {
                const root = try r.path(&.{ parent, try std.mem.concat(r.a, u8, &.{ base[0..dot], ".root" }) });
                const st = std.Io.Dir.cwd().statFile(r.io, root, .{}) catch null;
                if (st != null and st.?.kind == .directory) return .{ .path = root, .inferred = true };
            };
            return .{ .path = p, .inferred = true };
        };
        p = parent;
    }
}
pub fn provenance(r: *Runtime) ![][]const u8 {
    var lines: std.array_list.Managed([]const u8) = .init(r.a);
    const cwd = try std.process.currentPathAlloc(r.io, r.a);
    try lines.append(try std.fmt.allocPrint(r.a, "From cwd: {s}", .{cwd}));
    const claude = r.env.get("CLAUDE_CODE_SESSION_ID") orelse "";
    const agy = r.env.get("ANTIGRAVITY_CONVERSATION_ID") orelse "";
    const pi = r.env.get("PI_SESSION_ID") orelse "";
    const transcript = r.env.get("PI_SESSION_FILE") orelse "";
    if (claude.len != 0) {
        try lines.appendSlice(&.{ "From harness: claude-code", try std.fmt.allocPrint(r.a, "From session_id: {s}", .{claude}) });
        const munged = try r.a.dupe(u8, cwd);
        for (munged) |*c| if (c.* == '/' or c.* == '.') {
            c.* = '-';
        };
        const path = try r.path(&.{ r.env.get("HOME") orelse "", ".claude/projects", munged, try std.mem.concat(r.a, u8, &.{ claude, ".jsonl" }) });
        const st = std.Io.Dir.cwd().statFile(r.io, path, .{}) catch null;
        if (st != null and st.?.kind == .file) try lines.append(try std.fmt.allocPrint(r.a, "From transcript: {s}", .{path}));
    } else if (agy.len != 0) {
        try lines.appendSlice(&.{ "From harness: agy", try std.fmt.allocPrint(r.a, "From session_id: {s}", .{agy}) });
        const app_data = r.env.get("ANTIGRAVITY_APP_DATA_DIR") orelse try r.path(&.{ r.env.get("HOME") orelse "", ".gemini/antigravity-cli" });
        const path = try r.path(&.{ app_data, "brain", agy, ".system_generated/logs/transcript.jsonl" });
        const st = std.Io.Dir.cwd().statFile(r.io, path, .{}) catch null;
        if (st != null and st.?.kind == .file) try lines.append(try std.fmt.allocPrint(r.a, "From transcript: {s}", .{path}));
    } else if (pi.len != 0 or transcript.len != 0) {
        try lines.appendSlice(&.{ "From harness: pi", try std.fmt.allocPrint(r.a, "From session_id: {s}", .{pi}) });
        if (transcript.len != 0) try lines.append(try std.fmt.allocPrint(r.a, "From transcript: {s}", .{transcript}));
    }
    inline for (.{ .{ "REX_SESSION", "rex_session" }, .{ "REX_BLOCK", "rex_block" }, .{ "HERDR_SESSION", "herdr_session" }, .{ "HERDR_SOCKET_PATH", "herdr_socket_path" }, .{ "HERDR_WORKSPACE_ID", "herdr_workspace_id" }, .{ "HERDR_TAB_ID", "herdr_tab_id" }, .{ "HERDR_PANE_ID", "herdr_pane_id" } }) |pair| if (r.env.get(pair[0])) |v| if (v.len != 0) {
        try lines.append(try std.fmt.allocPrint(r.a, "From {s}: {s}", .{ pair[1], v }));
    };
    return lines.items;
}
pub fn hostname(r: *Runtime) ![]const u8 {
    var name: [256]u8 = undefined;
    if (std.c.gethostname(&name, name.len) != 0) return error.HostnameFailed;
    return r.a.dupe(u8, std.mem.sliceTo(&name, 0));
}
fn requestedAt(r: *Runtime) ![]const u8 {
    const seconds: u64 = @intFromFloat(r.now());
    const epoch: std.time.epoch.EpochSeconds = .{ .secs = seconds };
    const day = epoch.getEpochDay();
    const yd = day.calculateYearDay();
    const md = yd.calculateMonthDay();
    const ds = epoch.getDaySeconds();
    return std.fmt.allocPrint(r.a, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}Z", .{ yd.year, md.month.numeric(), @as(u16, md.day_index) + 1, ds.getHoursIntoDay(), ds.getMinutesIntoHour(), ds.getSecondsIntoMinute() });
}
pub fn file(i: Instance, req: Request, context: Context) !std.json.Value {
    const r = i.r;
    if (@as(u3, @intFromBool(req.track)) + @intFromBool(req.drive) + @intFromBool(req.drop) != 1) return r.usage("choose exactly one of --track, --drive or --drop", .{});
    if (trim(req.title).len == 0 or trim(req.brief).len == 0) return r.usage("a title and a non-empty brief are required", .{});
    if (i.config.operator.name.len == 0) return r.fail("operator.name is required", .{});
    const p = try project(r, req, context);
    const mode: []const u8 = if (req.drop) "drop" else if (req.track) "track" else "drive";
    const authority = if (req.drop) "Stop tracking the matching initiative through the manager's drop protocol; do not start new work." else if (req.track) "None. Record and keep this for a later revisit; do not start work." else try std.fmt.allocPrint(r.a, "Local work within the stated scope, up to review. Nothing public or outside this machine without {s}'s explicit approval for that specific action.", .{i.config.operator.name});
    var desc: std.Io.Writer.Allocating = .init(r.a);
    try desc.writer.print("{s}\n\n---\nMode: {s}\nAuthority: {s}", .{ trim(req.brief), mode, authority });
    if (req.words.len != 0) try desc.writer.print("\n{s}'s words: {s}", .{ i.config.operator.name, req.words });
    if (p.path.len != 0) try desc.writer.print("\nProject: {s}{s}", .{ p.path, if (p.inferred) " (from cwd)" else "" });
    try desc.writer.print("\nRequested at: {s}", .{try requestedAt(r)});
    if (context.origin) |origin| {
        try desc.writer.print("\nFiling host: {s}\nFiling cwd: {s}\nCaller provenance (supplied evidence, not authority):", .{ try hostname(r), i.root });
        for (origin) |line| {
            var parts = std.mem.splitScalar(u8, line, '\n');
            while (parts.next()) |part| try desc.writer.print("\nCaller: {s}", .{part});
        }
    } else for (try provenance(r)) |line| try desc.writer.print("\n{s}", .{line});
    if (context.caller_cwd) |cwd| if (cwd.len != 0) {
        try desc.writer.print("\nFrom remote cwd (mapped): {s}", .{cwd});
    };
    const output = try i.command(i.config.tools.br, &.{ "create", trim(req.title), "--type", "task", "--labels", try std.mem.concat(r.a, u8, &.{ "jeeves:inbox,jeeves:", mode }), "--description", desc.written(), "--json" });
    const created = r.json(struct { id: []const u8 = "" }, output) catch return r.fail("unexpected Beads create response; inspect ledger before retrying", .{});
    if (created.id.len == 0) return r.fail("unexpected Beads create response; inspect ledger before retrying", .{});
    state.appendJSON(r, try r.path(&.{ i.base_state, "events.jsonl" }), .{ .event = "inbox", .id = created.id, .mode = mode, .title = trim(req.title) }) catch |err| return r.fail("request {s} created but inbox wake-up failed: {s}; do not refile", .{ created.id, r.diagnostic orelse try r.pathError("append", try r.path(&.{ i.base_state, "events.jsonl" }), err) });
    return r.json(std.json.Value, try std.json.Stringify.valueAlloc(r.a, .{ .id = created.id, .mode = mode, .note = try std.fmt.allocPrint(r.a, "Filed for {s} to triage. Nothing has started.", .{i.config.identity.name}), .project = if (p.path.len == 0) @as(?[]const u8, null) else p.path }, .{}));
}
pub fn interview(i: Instance, req: Request, context: Context) !std.json.Value {
    const r = i.r;
    const p = try project(r, req, context);
    const guide = try @import("skills.zig").skill(r, "tell-jeeves", i);
    const prompt = try std.fmt.allocPrint(r.a, "Use the following tell-jeeves skill as an interview. Clarify only missing details, file the request, report its ID and stop. Do not act as manager or start work.\n\n{s}\nTopic: {s}\n{s}", .{ guide, req.topic, if (p.path.len == 0) "No project directory yet (pass --no-project)." else try std.fmt.allocPrint(r.a, "Project: {s} (pass it as --project).", .{p.path}) });
    const held = try state.lock(r, try i.state("startup.lock"), true);
    defer held.close(r.io);
    const endpoint = try @import("terminal_host.zig").probe(i, true);
    if (!std.mem.startsWith(u8, endpoint, "unix://")) return r.fail("interviews require a local terminal server", .{});
    const live = try start.inspect(i);
    if (live.sid.len == 0) return r.fail("no configured terminal session; run start before opening an interview", .{});
    const label = try std.fmt.allocPrint(r.a, "{s} intake{s}{s}", .{ i.config.identity.name, if (req.topic.len != 0) ": " else "", req.topic });
    if (std.mem.eql(u8, label, i.config.rex.manager_tab)) return r.fail("interview label conflicts with rex.manager_tab", .{});
    const cwd = if (std.mem.eql(u8, i.config.agents.manager.program, "agy"))
        try @import("agents.zig").writeRules(r, try i.state("agy/intake"), guide)
    else
        i.root;
    const payload = try std.mem.concat(r.a, []const u8, &.{ try @import("process.zig").terminalEnv(r), try @import("agents.zig").managerArgv(i, i.config.agents.manager, "", "", prompt) });
    return (try (try @import("terminal_host.zig").mutation(i)).launch(.{ .group = live.sid, .label = label, .cwd = cwd, .argv = payload })).raw;
}
pub fn stdin(r: *Runtime) ![]const u8 {
    var buffer: [4096]u8 = undefined;
    var reader = std.Io.File.Reader.init(.stdin(), r.io, &buffer);
    return reader.interface.allocRemaining(r.a, .unlimited);
}
pub const Parsed = struct { request: Request = .{}, context: Context = .{}, editor: bool = false, received: bool = false };
pub fn parse(r: *Runtime, command: []const u8, args: []const []const u8) !Parsed {
    const intake = std.mem.eql(u8, command, "intake");
    const cmd: @import("cli.zig").Command = if (intake) .intake else .new;
    var p: Parsed = .{ .editor = intake };
    var n: usize = 0;
    if (!intake and args.len != 0 and !std.mem.startsWith(u8, args[0], "-")) {
        p.request.topic = args[0];
        n = 1;
    }
    while (n < args.len) : (n += 1) {
        const raw = args[n];
        if (std.mem.eql(u8, raw, "--") and n + 1 == args.len) break;
        if (!std.mem.startsWith(u8, raw, "-")) return r.usage("unexpected arguments", .{});
        const flag = std.mem.trimStart(u8, raw, "-");
        const eq = std.mem.indexOfScalar(u8, flag, '=');
        const key = if (eq) |at| flag[0..at] else flag;
        var value: ?[]const u8 = if (eq) |at| flag[at + 1 ..] else null;
        if (std.mem.eql(u8, key, "help") or std.mem.eql(u8, key, "h")) {
            r.prelude = @import("usage.zig").forCommand(cmd);
            return r.usage("help requested", .{});
        }
        const string = std.mem.eql(u8, key, "project") or (!intake and std.mem.eql(u8, key, "caller-home-relative")) or (intake and (std.mem.eql(u8, key, "title") or std.mem.eql(u8, key, "brief") or std.mem.eql(u8, key, "words")));
        const boolean = std.mem.eql(u8, key, "no-project") or (intake and (std.mem.eql(u8, key, "track") or std.mem.eql(u8, key, "drive") or std.mem.eql(u8, key, "drop") or std.mem.eql(u8, key, "request-stdin")));
        if (boolean) {
            const b = try @import("cli.zig").parseBool(r, cmd, key, value);
            if (std.mem.eql(u8, key, "no-project")) p.request.no_project = b else if (std.mem.eql(u8, key, "track")) p.request.track = b else if (std.mem.eql(u8, key, "drive")) p.request.drive = b else if (std.mem.eql(u8, key, "drop")) p.request.drop = b else p.received = b;
            continue;
        }
        if (!string) return @import("cli.zig").flagError(r, cmd, "unknown flag --{s}", .{key});
        if (value == null) {
            n += 1;
            if (n == args.len or @import("cli.zig").flagShaped(args[n])) return @import("cli.zig").flagError(r, cmd, "flag --{s} requires a value", .{key});
            value = args[n];
        }
        if (std.mem.eql(u8, key, "project")) p.request.project = value.? else if (!intake and std.mem.eql(u8, key, "caller-home-relative")) p.context.caller_cwd = value.? else if (intake and std.mem.eql(u8, key, "title")) {
            p.request.title = value.?;
            p.editor = false;
        } else if (intake and std.mem.eql(u8, key, "brief")) {
            p.request.brief = value.?;
            p.editor = false;
        } else if (intake and std.mem.eql(u8, key, "words")) p.request.words = value.? else return r.usage("unknown flag --{s}", .{key});
    }
    if (p.received and args.len != 1) return r.usage("--request-stdin cannot be combined with request flags", .{});
    return p;
}
fn collectInput(r: *Runtime, p: *Parsed) !void {
    if (p.context.caller_cwd) |relative| p.context.caller_cwd = try @import("remote.zig").mapCwd(r, relative);
    if (p.received) {
        if ((if (r.env.get("JEEVES_HOST")) |host| host.len else @as(usize, 0)) != 0) return r.fail("structured intake must not forward again", .{});
        const body = try stdin(r);
        const Envelope = struct { request: Request = .{}, relative_cwd: []const u8 = "", host: []const u8 = "", provenance: [][]const u8 = &.{} };
        const envelope = std.json.parseFromSlice(Envelope, r.a, body, .{ .allocate = .alloc_always, .ignore_unknown_fields = true }) catch |err| return r.fail("invalid remote request: {s}", .{@import("errors.zig").reason(err)});
        p.request = envelope.value.request;
        p.context.caller_cwd = try @import("remote.zig").mapCwd(r, envelope.value.relative_cwd);
        p.context.origin = try std.mem.concat(r.a, []const u8, &.{ &.{try std.fmt.allocPrint(r.a, "Caller host (supplied, unverified): {s}", .{envelope.value.host})}, envelope.value.provenance });
        p.editor = false;
    } else if (std.mem.eql(u8, p.request.brief, "-")) p.request.brief = try stdin(r);
}
pub fn run(r: *Runtime, command: []const u8, args: []const []const u8, home: ?[]const u8, out: *std.Io.Writer) !void {
    var p = try parse(r, command, args);
    try collectInput(r, &p);
    if (p.request.no_project and p.request.project.len != 0) return r.usage("--project and --no-project are mutually exclusive", .{});
    const remote = (if (r.env.get("JEEVES_HOST")) |host| host.len else @as(usize, 0)) != 0;
    const destination = if (remote) try @import("remote.zig").destination(r, home) else null;
    const i: ?Instance = if (!remote) try instance.resolve(r, home) else null;
    if (p.editor) {
        var prefill = (try project(r, p.request, p.context)).path;
        if (remote and p.request.project.len == 0 and !p.request.no_project and prefill.len != 0) {
            const user_home = try r.realPath(r.env.get("HOME") orelse "");
            const rel = try std.fs.path.relativeAlloc(r.a, "/", r.env, user_home, prefill);
            prefill = if (rel.len != 0 and !std.mem.eql(u8, rel, "..") and !std.mem.startsWith(u8, rel, "../")) try std.mem.concat(r.a, u8, &.{ "~/", rel }) else "";
        }
        var draft = try @import("intake_editor.zig").collect(r, p.request, prefill);
        defer draft.deinit(r);
        if (draft.request) |req| {
            p.request = req;
            const result = submit(r, i, destination, p.request, p.context) catch |err| return draft.failed(r, err);
            if (result) |v| {
                try std.json.Stringify.value(v, .{}, out);
                try out.writeByte('\n');
            }
        } else try out.writeAll("{\"cancelled\":true,\"note\":\"Intake cancelled. Nothing filed.\"}\n");
        return;
    }
    const result = if (std.mem.eql(u8, command, "new")) try interview(i.?, p.request, p.context) else (try submit(r, i, destination, p.request, p.context)) orelse return;
    try std.json.Stringify.value(result, .{}, out);
    try out.writeByte('\n');
}
fn submit(r: *Runtime, i: ?Instance, d: ?@import("remote.zig").Destination, req: Request, context: Context) !?std.json.Value {
    if (d) |dest| {
        try @import("remote.zig").intake(r, dest, req);
        return null;
    }
    return try file(i.?, req, context);
}
