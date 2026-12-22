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

pub fn run(i: Instance, o: @import("cli.zig").Options, out: *std.Io.Writer) !void {
    const r = i.r;
    const path = try r.path(&.{ i.base_state, "rex" });
    const actions_path = try quote(r, try r.path(&.{ path, "actions.lua" }));
    const plugin_path = try quote(r, try r.path(&.{ path, "cockpit_plugin.lua" }));
    const include = try std.fmt.allocPrint(r.a, "dofile({s})", .{actions_path});
    const wrapper = try std.fmt.allocPrint(r.a, "dofile({s})", .{plugin_path});
    const checks = try config.inspect(r, actions_path, plugin_path);
    const header = try std.fmt.allocPrint(r.a, "local dir,home,exe = {s},{s},{s}\n", .{ try quote(r, path), try quote(r, i.root), try quote(r, try std.process.executablePathAlloc(r.io, r.a)) });
    var b: Bundle = .{ .assets = undefined, .contents = undefined, .receipt = undefined };
    inline for (names, 0..) |name, n| {
        const source = @embedFile("assets/rex/" ++ name);
        b.contents[n] = if (eq(u8, name, "actions.lua") or eq(u8, name, "cockpit_plugin.lua")) try std.mem.concat(r.a, u8, &.{ header, source }) else source;
        const hash = try safe.digest(r, b.contents[n]);
        b.assets[n] = .{ .name = name, .sha256 = hash };
        b.receipt[n] = .{ .name = name, .sha256 = hash };
    }
    const write = !o.dry_run and o.rex_action != .status;
    if (write and o.rex_action == .setup) _ = try Dir.cwd().createDirPathStatus(r.io, i.base_state, .fromMode(0o700));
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
    if (write and o.rex_action == .setup and b.state != .current) {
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
    if (write and o.rex_action == .remove and existing != null) {
        for (&b.assets) |*a| {
            if (a.state != .missing) try existing.?.deleteFile(r.io, a.name);
            a.state = .missing;
        }
        try existing.?.deleteFile(r.io, marker);
        try base.?.deleteDir(r.io, "rex");
        b.state = .missing;
    }
    const live = if (o.rex_action == .setup) try refresh(i, o.dry_run, blocked) else null;
    const removing = o.rex_action == .remove;
    const summary: Str = if (removing) "not installed" else switch (b.state) {
        .missing => "needs setup",
        .outdated => "needs update",
        .modified, .conflict => "needs review",
        .current => if (checks.wired()) "current and wired" else "needs Rex config",
    };
    if (o.json) {
        try std.json.Stringify.value(.{ .status = "ok", .schema = 2, .directory = path, .state = b.state, .summary = summary, .files = b.assets, .rex_config = checks, .include = include, .wrapper = wrapper, .plugin = config.plugin, .dry_run = o.dry_run, .live = live }, .{ .emit_null_optional_fields = false }, out);
        return out.writeByte('\n');
    }
    const color = r.color;
    try out.print("{f} {f}{s}\n", .{ color.paint(.bold, "Rex:"), color.paint(if (blocked) .red else .status, summary), if (o.dry_run) " (dry run)" else "" });
    for (b.assets) |a| try out.print("{f}: {f}\n", .{ color.paint(.cyan, a.name), color.paint(.status, @tagName(a.state)) });
    if (live) |l| {
        try out.print("Rex config reload: {f}\norg.jeeves.cockpit restart: {f}\n", .{ color.paint(.status, l.reload), color.paint(.status, l.restart) });
        if (l.reason) |reason| try out.print("Skipped: {s}.\n", .{reason});
    }
    if (blocked) try out.print("Inspect {s} for edits, unrelated files, unsafe permissions or links.\n", .{path});
    if (!removing and (b.state == .missing or b.state == .outdated)) try out.print("Run: {f}\n", .{color.paint(.cyan, "jeeves rex setup")});
    if (removing and checks.actions != .current and checks.plugin != .current and checks.wrapper != .current) return;
    try out.print("Rex config: {s}\n", .{checks.directory});
    inline for (.{ checks.actions, checks.wrapper, checks.plugin }, .{ "init.lua (actions)", "jeeves_cockpit.lua", "init.lua (cockpit)" }, .{ include, wrapper, config.plugin }) |state, label, line| {
        if (removing) {
            if (state == .current) try out.print("Remove from {s}:\n{s}\n", .{ label, line });
        } else {
            try out.print("{f}: {f}\n", .{ color.paint(.cyan, label), color.paint(.status, if (state == .not_configured) "not configured" else @tagName(state)) });
            if (state == .conflict) try out.writeAll("  Check permissions and links.\n");
            if (!blocked and (state == .missing or state == .not_configured)) try out.print("  {s}\n", .{line});
        }
    }
}
