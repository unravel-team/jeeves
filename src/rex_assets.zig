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
// The intent lives beside the directory. An older jeeves treats any extra file
// inside the directory as foreign.
const journal = "rex-recovery.json";
const Receipt = struct { name: Str, sha256: Str };
// One planned replacement: the bytes found before the write and the bytes to install.
const Change = struct { name: Str, old: ?Str = null, new: Str };
// The journal. It names the one stage file that init writes inside the directory.
// Init writes each file there, then renames it into place. The journal is on disk
// before the stage file exists, so a file with that exact name is a leftover of
// init. No other name proves that.
const Plan = struct { stage: Str, changes: [names.len]Change };
const stage_prefix = ".stage-";
const config = @import("rex_config.zig");
const files = @import("util").files;
const State = enum { current, outdated, missing, modified, conflict };
const Asset = struct { name: Str, sha256: Str, state: State = .missing };
const Bundle = struct {
    contents: [names.len]Str,
    receipt: [names.len]Receipt,
    assets: [names.len]Asset,
    state: State = .missing,
    // An interrupted init left this plan. Only a rerun of init removes it.
    intent: ?Plan = null,
    found: [names.len]?Str = @splat(null),
    // The digest of the marker bytes, if the marker exists.
    proof: ?Str = null,
    // The stage file that the pending plan names is still in the directory.
    stale: bool = false,

    fn inspect(b: *Bundle, r: *Runtime, d: Dir) !void {
        var st: std.c.Stat = undefined;
        if (std.c.fstat(d.handle, &st) != 0 or st.uid != std.c.getuid() or (try d.stat(r.io)).permissions.toMode() & 0o777 != 0o700) return error.UnsafePath;
        // A pending intent means that init must finish, even if every file is in place.
        b.state = if (b.intent == null) .current else .outdated;
        var it = d.iterate();
        while (try it.next(r.io)) |entry| {
            if (eq(u8, entry.name, marker)) continue;
            for (names) |name| {
                if (eq(u8, name, entry.name)) break;
            } else if (b.intent != null and entry.kind == .file and eq(u8, entry.name, b.intent.?.stage)) {
                b.stale = true;
            } else {
                // Any other file belongs to someone else, whatever its name looks like.
                b.state = .conflict;
            }
        }
        // An interrupted first install has an intent and no marker yet.
        const old: ?[names.len]Receipt = if (safe.readAt(r, d, marker)) |proof| blk: {
            const receipt = try std.json.parseFromSliceLeaky([names.len]Receipt, r.a, proof, .{});
            if (!eq(u8, proof, try std.json.Stringify.valueAlloc(r.a, receipt, .{}))) return error.InvalidReceipt;
            b.proof = try safe.digest(r, proof);
            break :blk receipt;
        } else |err| if (err == error.FileNotFound and b.intent != null) null else return err;
        for (&b.assets, b.contents, 0..) |*asset, expected, n| {
            if (old) |receipt| if (!eq(u8, receipt[n].name, asset.name) or receipt[n].sha256.len != 64) return error.InvalidReceipt;
            if (safe.readAt(r, d, asset.name)) |data| {
                const hash = try safe.digest(r, data);
                b.found[n] = hash;
                // Jeeves wrote the bytes if the marker or the pending intent names them.
                // Any other bytes are an edit by the user.
                var ours = if (old) |receipt| eq(u8, receipt[n].sha256, hash) else false;
                if (b.intent) |plan| ours = ours or eq(u8, plan.changes[n].new, hash) or eq(u8, plan.changes[n].old orelse "", hash);
                asset.state = if (!ours) .modified else if (!eq(u8, data, expected)) .outdated else .current;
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

fn stageName(name: Str) bool {
    const id = name[@min(name.len, stage_prefix.len)..];
    return std.mem.startsWith(u8, name, stage_prefix) and id.len == 32 and std.mem.indexOfNone(u8, id, "0123456789abcdef") == null;
}

fn pending(r: *Runtime, root: Dir) !?Plan {
    const bytes = safe.readAt(r, root, journal) catch |err| return if (err == error.FileNotFound) null else err;
    const plan = try std.json.parseFromSliceLeaky(Plan, r.a, bytes, .{});
    // The journal gives authority to remove one file. Accept only a name that init makes.
    if (!stageName(plan.stage)) return error.InvalidJournal;
    for (plan.changes, names) |change, name| {
        if (!eq(u8, change.name, name) or change.new.len != 64 or (change.old orelse change.new).len != 64) return error.InvalidJournal;
    }
    return plan;
}

fn syncDir(r: *Runtime, d: Dir) !void {
    try (std.Io.File{ .handle = d.handle, .flags = .{ .nonblocking = false } }).sync(r.io);
}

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
// Write `data` to the stage file, then move it to `name`. `expected` is the digest
// that the inspection found at `name`, or null if no file was there. If the file
// changed since then, the user edited it during the update, and the write stops.
// A failure leaves the stage file. The journal names it, and the next init removes it.
fn install(r: *Runtime, d: Dir, stage: Str, name: Str, data: Str, expected: ?Str) !void {
    {
        const file = try d.createFile(r.io, stage, .{ .exclusive = true, .permissions = .fromMode(0o600) });
        defer file.close(r.io);
        try file.writeStreamingAll(r.io, data);
        try file.sync(r.io);
    }
    const current: ?Str = if (safe.readAt(r, d, name)) |bytes| try safe.digest(r, bytes) else |err| if (err == error.FileNotFound) null else return err;
    if (!eq(u8, current orelse "", expected orelse "")) return error.ChangedDuringUpdate;
    // renamePreserve never replaces a file that appeared after the check above.
    if (expected == null) try d.renamePreserve(stage, d, name, r.io) else try d.rename(stage, d, name, r.io);
}

test "install never replaces a file that changed after the inspection" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const env: std.process.Environ.Map = .init(arena.allocator());
    var r: Runtime = .{ .a = arena.allocator(), .io = std.testing.io, .env = &env };
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const stage = stage_prefix ++ "0123456789abcdef0123456789abcdef";
    const seen = try safe.digest(&r, "old");

    try tmp.dir.writeFile(r.io, .{ .sub_path = "a.lua", .data = "old" });
    try install(&r, tmp.dir, stage, "a.lua", "new", seen);
    try std.testing.expectEqualStrings("new", try safe.readAt(&r, tmp.dir, "a.lua"));
    try std.testing.expectError(error.FileNotFound, tmp.dir.statFile(r.io, stage, .{}));

    // The user saved an edit after the inspection read "old".
    try tmp.dir.writeFile(r.io, .{ .sub_path = "a.lua", .data = "edit" });
    try std.testing.expectError(error.ChangedDuringUpdate, install(&r, tmp.dir, stage, "a.lua", "new", seen));
    try std.testing.expectEqualStrings("edit", try safe.readAt(&r, tmp.dir, "a.lua"));
    try tmp.dir.deleteFile(r.io, stage);

    // The user created the file after the inspection found none.
    try std.testing.expectError(error.ChangedDuringUpdate, install(&r, tmp.dir, stage, "a.lua", "new", null));
    try std.testing.expectEqualStrings("edit", try safe.readAt(&r, tmp.dir, "a.lua"));
    try tmp.dir.deleteFile(r.io, stage);

    // The user removed the file after the inspection read it.
    try tmp.dir.deleteFile(r.io, "a.lua");
    try std.testing.expectError(error.ChangedDuringUpdate, install(&r, tmp.dir, stage, "a.lua", "new", seen));
    try std.testing.expectError(error.FileNotFound, tmp.dir.statFile(r.io, "a.lua", .{}));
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
        return .{ .reason = "no local Rex server reachable or rex unavailable. Rex loads the cockpit when it next starts" };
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
    // One init at a time reads the intent, writes the files and removes the intent.
    const held = if (write) try files.lock(r, try r.path(&.{ i.base_state, "rex.lock" }), true) else null;
    defer if (held) |f| f.close(r.io);
    var base = safe.directory(r, i.base_state, "") catch |err| switch (err) {
        error.FileNotFound => null,
        else => return err,
    };
    defer if (base) |*d| d.close(r.io);
    var existing: ?Dir = null;
    defer if (existing) |*d| d.close(r.io);
    if (base) |root| {
        b.intent = pending(r, root) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => blk: {
                if (write) return r.fail("cannot finish the previous Rex file update ({s}); inspect {s}", .{ @errorName(err), try r.path(&.{ i.base_state, journal }) });
                b.conflict();
                break :blk null;
            },
        };
        existing = root.openDir(r.io, "rex", .{ .follow_symlinks = false, .iterate = true }) catch |err| switch (err) {
            error.FileNotFound => null,
            else => blk: {
                b.conflict();
                break :blk null;
            },
        };
        if (existing) |d| {
            if (b.state != .conflict) b.inspect(r, d) catch b.conflict();
        }
    }
    const blocked = b.state == .modified or b.state == .conflict;
    if (write and blocked) return r.fail("refusing modified or foreign Rex files, unsafe permissions or symlinks: {s}", .{path});
    if (write and b.state != .current) {
        // Record the plan before the first write. If init stops between two files,
        // or before the marker, the next init reads the plan and accepts both the
        // old and the new bytes as its own. A rerun keeps the stage name of the
        // pending plan, so the journal always names any leftover stage file.
        var plan: Plan = .{ .stage = if (b.intent) |old| old.stage else blk: {
            var random: [16]u8 = undefined;
            try r.io.randomSecure(&random);
            break :blk try std.mem.concat(r.a, u8, &.{ stage_prefix, &std.fmt.bytesToHex(random, .lower) });
        }, .changes = undefined };
        for (&plan.changes, b.receipt, b.found) |*change, rec, found| change.* = .{ .name = rec.name, .old = found, .new = rec.sha256 };
        // atomicBytes syncs the journal and its directory before it returns.
        try files.atomicBytes(r, try r.path(&.{ i.base_state, journal }), try std.json.Stringify.valueAlloc(r.a, plan, .{}));
        if (existing == null) {
            try base.?.createDir(r.io, "rex", .fromMode(0o700));
            existing = try base.?.openDir(r.io, "rex", .{ .follow_symlinks = false });
        }
        const d = existing.?;
        if (b.stale) try d.deleteFile(r.io, plan.stage);
        const proof = try std.json.Stringify.valueAlloc(r.a, b.receipt, .{});
        const changed = "a Rex file changed during the update. Jeeves did not replace it. Review {s}, then run jeeves init again";
        for (&b.assets, b.contents, b.found) |*a, data, found| {
            if (a.state != .current) install(r, d, plan.stage, a.name, data, found) catch |err| return if (err == error.ChangedDuringUpdate) r.fail(changed, .{try r.path(&.{ path, a.name })}) else err;
            a.state = .current;
        }
        if (!eq(u8, b.proof orelse "", try safe.digest(r, proof))) install(r, d, plan.stage, marker, proof, b.proof) catch |err| return if (err == error.ChangedDuringUpdate) r.fail(changed, .{try r.path(&.{ path, marker })}) else err;
        try syncDir(r, d);
        try base.?.deleteFile(r.io, journal);
        try syncDir(r, base.?);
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
