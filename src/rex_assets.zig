// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const safe = @import("confined.zig");
const Runtime = @import("runtime.zig").Runtime;
const Instance = @import("instance.zig").Instance;
const Dir = std.Io.Dir;
const Str = []const u8;
const eq = std.mem.eql;
const names = [_]Str{ "actions.lua", "cockpit_core.lua", "cockpit_plugin.lua", "bridge.lua" };
const marker = ".jeeves-rex.json";
const Receipt = struct { name: Str, sha256: Str };
const config = @import("rex_config.zig");
const State = enum { current, outdated, missing, modified, conflict };
const Asset = struct { name: Str, sha256: Str, state: State = .missing };
const Bundle = struct {
    contents: [names.len]Str,
    receipt: [names.len]Receipt,
    assets: [names.len]Asset,
    state: State = .missing,

    fn inspect(b: *Bundle, r: *Runtime, d: Dir) !void {
        var st: std.c.Stat = undefined;
        if (std.c.fstat(d.handle, &st) != 0 or st.uid != std.c.getuid() or (try d.stat(r.io)).permissions.toMode() & 0o777 != 0o700) return error.UnsafePath;
        b.state = .current;
        var it = d.iterate();
        while (try it.next(r.io)) |entry| {
            if (eq(u8, entry.name, marker)) continue;
            for (names) |name| {
                if (eq(u8, name, entry.name)) break;
            } else b.state = .conflict;
        }
        const proof = try safe.readAt(r, d, marker);
        const old = try std.json.parseFromSliceLeaky([names.len]Receipt, r.a, proof, .{});
        if (!eq(u8, proof, try std.json.Stringify.valueAlloc(r.a, old, .{}))) return error.InvalidReceipt;
        for (&b.assets, old, b.contents) |*asset, rec, expected| {
            if (!eq(u8, rec.name, asset.name) or rec.sha256.len != 64) return error.InvalidReceipt;
            if (safe.readAt(r, d, rec.name)) |data| {
                asset.state = if (!eq(u8, rec.sha256, try safe.digest(r, data))) .modified else if (!eq(u8, data, expected)) .outdated else .current;
            } else |err| {
                asset.state = if (err == error.FileNotFound) .missing else .conflict;
            }
            // The most severe state determines whether a write is safe.
            if (@backingInt(asset.state) > @backingInt(b.state)) b.state = asset.state;
        }
    }

    fn conflict(b: *Bundle) void {
        b.state = .conflict;
        for (&b.assets) |*asset| asset.state = .conflict;
    }
};

// Decimal byte escapes work in Lua 5.1, including before a digit.
fn quote(r: *Runtime, s: Str) !Str {
    var w: std.Io.Writer.Allocating = .init(r.a);
    try w.writer.writeByte('"');
    for (s) |c| {
        if (c < 32 or c >= 127 or c == '"' or c == '\\') try w.writer.print("\\{d:0>3}", .{c}) else try w.writer.writeByte(c);
    }
    try w.writer.writeByte('"');
    return w.written();
}
fn install(r: *Runtime, d: Dir, name: Str, data: Str, replace: bool) !void {
    var tmp = try d.createFileAtomic(r.io, name, .{ .replace = replace, .permissions = .fromMode(0o600) });
    defer tmp.deinit(r.io);
    try tmp.file.writeStreamingAll(r.io, data);
    if (replace) try tmp.replace(r.io) else try tmp.link(r.io);
}
const Live = struct {
    reload: Str = "skipped",
    restart: Str = "skipped",
    reason: ?Str = null,
};

fn refresh(i: Instance, dry_run: bool, blocked: bool) !Live {
    if (blocked) return .{ .reason = "review managed files first" };
    if (dry_run) return .{ .reload = "would reload if local Rex is running", .restart = "would restart if loaded" };
    const r = i.r;
    var host: @import("terminal_host.zig").Host = .{ .i = i, .owned = .{ .backend = "rex" } };
    // Pin both mutations to the local socket selected by the Rex CLI.
    const endpoint = host.probe(false) catch |err| {
        _ = r.takeDiagnostic(err);
        return .{ .reason = "no local Rex server reachable or rex unavailable" };
    };
    if (!std.mem.startsWith(u8, endpoint, "unix://")) return .{ .reason = "no local Rex server selected" };
    host.owned.server = endpoint;
    const reload = host.api("server.config_reload", struct {}{}) catch |err|
        return r.fail("Rex files current; config reload failed: {s}", .{r.takeDiagnostic(err)});
    const Diagnostic = struct { severity: Str = "", message: Str = "" };
    const result = r.json(struct { diagnostics: []const std.json.Value = &.{} }, reload) catch
        return r.fail("Rex files current; invalid config reload response: {s}", .{reload});
    if (result.diagnostics.len != 0) {
        var items: std.array_list.Managed(Str) = .init(r.a);
        for (result.diagnostics) |raw| {
            const raw_json = try std.json.Stringify.valueAlloc(r.a, raw, .{});
            if (r.json(Diagnostic, raw_json) catch null) |d| {
                if (d.message.len > 0) {
                    try items.append(if (d.severity.len > 0) try std.fmt.allocPrint(r.a, "{s}: {s}", .{ d.severity, d.message }) else d.message);
                    continue;
                }
            }
            try items.append(raw_json);
        }
        return r.fail("Rex files current; config reload diagnostics: {s}", .{try std.mem.join(r.a, "; ", items.items)});
    }

    const status = host.api("server.status", struct {}{}) catch |err|
        return r.fail("Rex config reloaded; server.status failed: {s}", .{r.takeDiagnostic(err)});
    const server = r.json(struct { plugins: []const struct { name: Str } = &.{} }, status) catch
        return r.fail("Rex config reloaded; invalid server.status response", .{});
    for (server.plugins) |p| {
        if (!eq(u8, p.name, "org.jeeves.cockpit")) continue;
        _ = host.api("server.plugin_restart", .{ .name = p.name }) catch |err|
            return r.fail("Rex config reloaded; restart of {s} failed: {s}", .{ p.name, r.takeDiagnostic(err) });
        return .{ .reload = "reloaded", .restart = "restarted" };
    }
    return .{ .reload = "reloaded", .reason = "plugin not loaded" };
}

fn includePath(r: *Runtime, path: Str) !config.Include {
    const absolute = try quote(r, path);
    const raw_home = r.env.get("HOME") orelse "";
    const home = if (std.fs.path.isAbsolute(raw_home)) try @import("instance.zig").canonicalFuture(r, raw_home) else "";
    const portable = home.len > 0 and std.mem.startsWith(u8, path, home) and path.len > home.len and path[home.len] == '/';
    const suffix = if (portable) try quote(r, path[home.len..]) else null;
    return .{
        .absolute = absolute[1 .. absolute.len - 1],
        .suffix = if (suffix) |s| s[1 .. s.len - 1] else null,
        .line = if (suffix) |s| try std.fmt.allocPrint(r.a, "dofile(os.getenv(\"HOME\") .. {s})", .{s}) else try std.fmt.allocPrint(r.a, "dofile({s})", .{absolute}),
    };
}

const Report = struct {
    directory: Str,
    state: State,
    files: [names.len]Asset,
    rex_config: config.Checks,
    include: Str,
    wrapper: Str,
    plugin: Str = config.plugin,
    status: Str = "ok",
    dry_run: bool,
    live: Live,
};

fn prepare(i: Instance, write: bool) !Report {
    const r = i.r;
    const path = try r.path(&.{ i.base_state, "rex" });
    const actions = try includePath(r, try r.path(&.{ path, "actions.lua" }));
    const wrapper = try includePath(r, try r.path(&.{ path, "cockpit_plugin.lua" }));
    var checks = try config.inspect(r, actions, wrapper);
    // The server may have started under launchd, without the operator's tool directories.
    var dirs: std.array_list.Managed(Str) = .init(r.a);
    for ([_]Str{ i.config.tools.rex, i.config.tools.br }) |tool| {
        const dir = std.fs.path.dirname(tool) orelse continue;
        if (std.fs.path.isAbsolute(dir) and std.mem.indexOfScalar(u8, dir, ':') == null) try dirs.append(dir);
    }
    const header = try std.fmt.allocPrint(r.a, "local dir,home,exe,tool_dirs = {s},{s},{s},{s}\n", .{ try quote(r, path), try quote(r, i.root), try quote(r, try std.process.executablePathAlloc(r.io, r.a)), try quote(r, try std.mem.join(r.a, ":", dirs.items)) });
    var b: Bundle = .{ .assets = undefined, .contents = undefined, .receipt = undefined };
    inline for (names, 0..) |name, n| {
        const source = @embedFile("assets/rex/" ++ name);
        // The presentation layer travels inside the plugin file. A fifth
        // managed file would make every existing installation a conflict.
        b.contents[n] = if (eq(u8, name, "cockpit_plugin.lua"))
            try std.mem.concat(r.a, u8, &.{ header, "local load_ux = function()\n", @embedFile("assets/rex/cockpit_ux.lua"), "end\n", source })
        else if (eq(u8, name, "actions.lua"))
            try std.mem.concat(r.a, u8, &.{ header, source })
        else
            source;
        const hash = try safe.digest(r, b.contents[n]);
        b.assets[n] = .{ .name = name, .sha256 = hash };
        b.receipt[n] = .{ .name = name, .sha256 = hash };
    }
    if (write) _ = try Dir.cwd().createDirPathStatus(r.io, i.base_state, .fromMode(0o700));
    var base = safe.directory(r, i.base_state, "") catch |err| switch (err) {
        error.FileNotFound => null,
        else => return err,
    };
    defer if (base) |*d| d.close(r.io);
    var existing: ?Dir = null;
    defer if (existing) |*d| d.close(r.io);
    if (base) |root| {
        existing = root.openDir(r.io, "rex", .{ .follow_symlinks = false, .iterate = true }) catch |err| switch (err) {
            error.FileNotFound => null,
            else => blk: {
                b.conflict();
                break :blk null;
            },
        };
        if (existing) |d| b.inspect(r, d) catch b.conflict();
    }
    const blocked = b.state == .modified or b.state == .conflict;
    if (write and blocked) return r.fail("refusing modified or foreign Rex files, unsafe permissions or symlinks: {s}", .{path});
    if (write and b.state != .current) {
        const upgrade = existing != null;
        if (!upgrade) {
            try base.?.createDir(r.io, "rex", .fromMode(0o700));
            existing = try base.?.openDir(r.io, "rex", .{ .follow_symlinks = false });
        }
        for (&b.assets, b.contents) |*a, data| {
            if (a.state != .current) try install(r, existing.?, a.name, data, a.state == .outdated);
            a.state = .current;
        }
        try install(r, existing.?, marker, try std.json.Stringify.valueAlloc(r.a, b.receipt, .{}), upgrade);
        b.state = .current;
    }
    if (write and !checks.wired()) {
        try config.wire(r, checks, actions, wrapper);
        checks = try config.inspect(r, actions, wrapper);
        if (!checks.wired()) return r.fail("Check the appended Rex lines in {s} before reloading.", .{checks.directory});
    }
    return .{ .directory = path, .state = b.state, .files = b.assets, .rex_config = checks, .include = actions.line, .wrapper = wrapper.line, .dry_run = !write, .live = .{} };
}

pub fn doctor(i: Instance) !@import("doctor.zig").Check {
    const report = try prepare(i, false);
    const c = report.rex_config;
    var detail: std.Io.Writer.Allocating = .init(i.r.a);
    for (report.files) |file| try detail.writer.print("{s}: {s}; ", .{ file.name, @tagName(file.state) });
    try detail.writer.print("init.lua actions: {s}, plugin: {s}; jeeves_cockpit.lua: {s}", .{ @tagName(c.actions), @tagName(c.plugin), @tagName(c.wrapper) });
    return .{ .name = "Rex cockpit", .optional = true, .ok = report.state == .current and c.wired(), .detail = detail.written(), .fix = "Review local edits, then run jeeves init." };
}

pub fn setup(i: Instance, dry_run: bool, json: bool, out: *std.Io.Writer) !void {
    var report = try prepare(i, !dry_run);
    const c = report.rex_config;
    const blocked = report.state == .modified or report.state == .conflict or c.actions == .conflict or c.wrapper == .conflict;
    report.live = try refresh(i, dry_run, blocked);
    if (json) {
        try std.json.Stringify.value(report, .{ .emit_null_optional_fields = false }, out);
        return out.writeByte('\n');
    }
    const color = i.r.color;
    try out.print("{f} {s}{s}\n", .{ color.paint(.bold, "Rex:"), report.directory, if (dry_run) " (dry run)" else "" });
    for (report.files) |file| try out.print("{s}: {s}\n", .{ file.name, @tagName(file.state) });
    try out.print("Rex config: {s}\n", .{c.directory});
    inline for (.{ c.actions, c.wrapper, c.plugin }, .{ "init.lua (actions)", "jeeves_cockpit.lua", "init.lua (cockpit)" }, .{ report.include, report.wrapper, config.plugin }) |state, label, line| {
        try out.print("{s}: {s}\n", .{ label, @tagName(state) });
        if (!blocked and state != .current) try out.print("  Would append: {s}\n", .{line});
    }
    try out.print("Rex config reload: {s}\norg.jeeves.cockpit restart: {s}\n", .{ report.live.reload, report.live.restart });
    if (report.live.reason) |reason| try out.print("Skipped: {s}.\n", .{reason});
}
