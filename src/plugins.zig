// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const R = @import("runtime.zig").Runtime;
const m = @import("plugin_manifest.zig");
const store = @import("plugin_store.zig");
const Store = store.Store;
const jobs = @import("plugin_runtime.zig");
const Rc = store.Receipt;
const Dir = std.Io.Dir;
const eq = m.eq;
const markets = @import("plugin_marketplace.zig");
const inst = @import("instance.zig");
fn reason(r: *R, err: anyerror) []const u8 {
    if (r.diagnostic != null) return r.takeDiagnostic(err);
    return switch (err) {
        error.BeadCreateFailed => "br create failed without a Bead ID",
        error.MissingManifest => "archive does not contain a regular plugin.json at its root",
        error.InvalidGzipFooter => "archive gzip checksum or size does not match",
        error.TrailingArchiveData => "unexpected bytes after the archive",
        error.InvalidTarEnd => "archive is missing its tar end marker",
        error.InvalidTarAttribute, error.UnsupportedTarSizeOverride => "unsupported or malformed tar metadata",
        error.AuthorityNotPrivate => "plugin authority directory must have mode 0700",
        error.UnsafeAuthorityFile => "authority file must belong to the operator and have mode 0600",
        error.UnsafeReviewInput => "review input must belong to the operator and have mode 0600",
        error.MissingWorkerExecutable => "instance worker executable must be an absolute path",
        error.InvalidHookResponse => "hook response has invalid fields or values",
        error.HookFailed => "hook exited unsuccessfully",
        error.TickTimeout => "hook exceeded its time limit",
        error.UnknownReviewRequiresInspection => "unknown review receipt requires inspection",
        error.ArchiveLimit => "archive exceeds its size or entry limit",
        error.ArchivePinMismatch, error.ReleasePinMismatch => "SHA-256 digest does not match the operator pin",
        error.PluginAlreadyActive => "plugin ID is already active",
        error.ReleaseIdentityMismatch, error.UpgradeIdentityMismatch => "manifest identity does not match the requested release or ID",
        else => @import("errors.zig").reason(err),
    };
}
fn json(r: *R, v: anytype) ![]const u8 {
    return std.json.Stringify.valueAlloc(r.a, v, .{ .escape_unicode = true });
}
fn emit(out: *std.Io.Writer, v: anytype) !void {
    try std.json.Stringify.value(v, .{ .escape_unicode = true }, out);
    try out.writeByte('\n');
}
pub fn confirmPackage(r: *R, rc: Rc, v: m.V, files: ?usize) !void {
    try confirmWithWarning(r, .{
        .operation = rc.operation,
        .id = rc.id,
        .version = rc.version,
        .scope = rc.scope,
        .source = rc.source,
        .commit = rc.commit,
        .digest = rc.digest,
        .previous_digest = rc.previous_digest,
        .entry = v.object.get("entry"),
        .skills = m.list(v, "skills"),
        .prompts = m.list(v, "prompts"),
        .marketplace = rc.marketplace,
        .catalog_revision = rc.catalog_revision,
        .subdir = rc.subdir,
        .unsupported = m.list(v, "unsupported"),
        .commands = m.list(v, "commands"),
        .hooks_and_effects = m.list(v, "hooks"),
        .prerequisites = m.list(v, "prerequisites"),
        .file_count = files,
    }, if (rc.digest == null) "Future edits to this linked plugin run immediately; continue? [y/N] " else "Third-party plugin runs with your user permissions; continue? [y/N] ");
}
pub fn confirm(r: *R, proposal: anytype) !void {
    return confirmWithWarning(r, proposal, "Continue? [y/N] ");
}
fn confirmWithWarning(r: *R, proposal: anytype, warning: []const u8) !void {
    const tty = Dir.cwd().openFile(r.io, "/dev/tty", .{ .mode = .read_write }) catch return r.fail("plugin mutation requires confirmation on a controlling terminal", .{});
    defer tty.close(r.io);
    var summary: std.Io.Writer.Allocating = .init(r.a);
    const fields = try r.json(m.V, try json(r, proposal));
    for (fields.object.keys(), fields.object.values()) |label, value| {
        try summary.writer.print("{s}: ", .{label});
        try emit(&summary.writer, value);
    }
    try tty.writeStreamingAll(r.io, summary.written());
    try tty.writeStreamingAll(r.io, warning);
    var buf: [64]u8 = undefined;
    var input = tty.readerStreaming(r.io, &buf);
    const answer = input.interface.takeDelimiterInclusive('\n') catch return r.fail("plugin mutation not confirmed", .{});
    if (!std.ascii.eqlIgnoreCase(answer, "yes\n") and !std.ascii.eqlIgnoreCase(answer, "y\n")) return r.fail("plugin mutation not confirmed", .{});
}
fn pathEnv(r: *R) ![]const u8 {
    var paths: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, r.env.get("PATH") orelse "", ':');
    while (it.next()) |p| {
        if (std.fs.path.isAbsolute(p)) try paths.append(r.a, p);
    }
    return std.mem.join(r.a, ":", paths.items);
}
fn problems(r: *R, dir: Dir, v: m.V, path_env: []const u8) ![]const []const u8 {
    var result: std.ArrayList([]const u8) = .empty;
    for (m.list(v, "prerequisites")) |x| {
        const k = m.str(x, "kind");
        const p = m.str(x, "value");
        if (eq(k, "file")) {
            if (m.file(r, dir, p)) |f| {
                f.close(r.io);
                continue;
            } else |_| {}
        } else {
            var it = std.mem.tokenizeScalar(u8, path_env, ':');
            while (it.next()) |base| {
                const f = try r.path(&.{ base, p });
                const st = Dir.cwd().statFile(r.io, f, .{}) catch continue;
                if (st.kind != .file) continue;
                Dir.cwd().access(r.io, f, .{ .execute = true }) catch continue;
                break;
            } else {
                try result.append(r.a, try std.fmt.allocPrint(r.a, "missing executable: {s}", .{p}));
            }
            continue;
        }
        try result.append(r.a, try std.fmt.allocPrint(r.a, "missing {s}: {s}", .{ k, p }));
    }
    return result.items;
}
const Info = struct { receipt: Rc, manifest: ?m.V = null, enabled: bool = false, problems: []const []const u8 = &.{}, last_tick: ?@import("plugin_tick.zig").Last = null };
pub fn manifest(r: *R, dir: Dir, rc: Rc) !m.V {
    const v = try m.loadWith(r, dir, rc.catalog_defaults);
    if (!eq(m.str(v, "id"), rc.id) or (rc.digest != null and !eq(m.str(v, "version"), rc.version))) return r.fail("plugin.json identity differs from receipt", .{});
    return v;
}
fn inspect(s: Store, rc: Rc, result: *Info) !void {
    result.enabled = try jobs.enabled(s, rc);
    result.last_tick = try @import("plugin_tick.zig").last(s, rc);
    var dir = try s.tree(rc);
    defer dir.close(s.r.io);
    const v = try manifest(s.r, dir, rc);
    result.manifest = v;
    result.problems = try problems(s.r, dir, v, try pathEnv(s.r));
}
fn info(s: Store, rc: Rc) !Info {
    var result = Info{ .receipt = rc };
    inspect(s, rc, &result) catch |err| {
        const p = try s.r.a.alloc([]const u8, 1);
        p[0] = reason(s.r, err);
        result.problems = p;
    };
    return result;
}
fn less(_: void, a: Info, b: Info) bool {
    return std.mem.lessThan(u8, a.receipt.id, b.receipt.id);
}
fn listing(s: Store) ![]Info {
    var rows: std.ArrayList(Info) = .empty;
    var it = s.receipts.iterate();
    while (try it.next(s.r.io)) |e| {
        if (!std.mem.endsWith(u8, e.name, ".json")) continue;
        const id = e.name[0 .. e.name.len - 5];
        const rc = (try s.get(id)) orelse continue;
        if (rc.active) try rows.append(s.r.a, try info(s, rc));
    }
    std.mem.sort(Info, rows.items, {}, less);
    return rows.items;
}
fn human(out: *std.Io.Writer, x: Info) !void {
    try out.print("{s} {s} {s}\n", .{ x.receipt.id, x.receipt.version, if (x.problems.len != 0) "unavailable" else if (x.receipt.digest == null) "linked" else if (x.enabled) "enabled" else "installed" });
    try out.print("  scope: {s}; source: {f}; commit: {s}; session: {s}; background schedule: {s}. Reload the host session after changes.\n", .{ @tagName(x.receipt.scope), std.json.fmt(x.receipt.source, .{ .escape_unicode = true }), x.receipt.commit orelse "-", if (x.receipt.session_enabled) "enabled" else "disabled", if (x.enabled) "enabled" else "disabled" });
    if (x.manifest) |v| for (m.list(v, "unsupported")) |item| try out.print("  unsupported: {f}\n", .{std.json.fmt(item, .{})});
    if (x.receipt.session_scope) |scope| try out.print("  session override: {s}\n", .{@tagName(scope)});
    if (x.last_tick) |last_| {
        try out.print("  last_tick: {s} at {s}", .{ @tagName(last_.status), last_.observed_at });
        if (last_.reason) |why| try out.print(" ({s})", .{why});
        try out.writeByte('\n');
    }
    for (x.problems) |p| {
        try out.writeAll("  ");
        try emit(out, p);
    }
}
pub fn doctor(r: *R, home: ?[]const u8, interval: f64, out: *std.Io.Writer, report: *@import("doctor.zig").Report) !void {
    var s = Store.open(r, home, false) catch |err| {
        if (err != error.FileNotFound) try registryWarning(r, out, report, err);
        return;
    };
    defer s.close();
    const rows = listing(s) catch |err| return registryWarning(r, out, report, err);
    for (rows) |x| {
        if (x.enabled and eq(x.receipt.id, "session_learning") and interval > 900) {
            const detail = "Set watch.interval_seconds to 900 or less: gaps over 15 minutes reset the two-hour quiet window.";
            if (report.machine) try report.entries.append(.{ .name = "session_learning watch interval", .optional = true, .status = "warn", .detail = detail }) else try out.print("warn session_learning: {s}\n", .{detail});
        }
        if (!report.machine) try human(out, x) else try report.entries.append(.{ .name = x.receipt.id, .optional = true, .status = if (x.problems.len == 0) "ok" else "warn", .detail = if (x.problems.len == 0) x.receipt.version else try std.mem.join(r.a, "; ", x.problems) });
    }
}
fn registryWarning(r: *R, out: *std.Io.Writer, report: *@import("doctor.zig").Report, err: anyerror) !void {
    const why = r.takeDiagnostic(err);
    if (report.machine) return report.entries.append(.{ .name = "plugin registry", .optional = true, .status = "warn", .detail = why });
    try out.writeAll("warn plugin registry (optional): ");
    try emit(out, why);
}
fn execute(s: Store, home: ?[]const u8, rc: Rc, args: []const []const u8, out: *std.Io.Writer) !void {
    const r = s.r;
    var dir = try s.tree(rc);
    defer dir.close(r.io);
    const v = try manifest(r, dir, rc);
    const cmd = for (m.list(v, "commands")) |x| {
        if (eq(m.str(x, "name"), args[0])) break x;
    } else return r.usage("undeclared plugin verb for {s}", .{rc.id});
    const tick = eq(m.str(cmd, "mode"), "watch.tick");
    if (tick and (args.len != 1 or home == null)) return r.usage("watch.tick requires explicit --home and no command arguments", .{});
    if (tick and rc.digest == null) return r.fail("watch.tick requires an immutable package", .{});
    if (eq(m.str(cmd, "role"), "main")) {
        for (@import("worker_intercom.zig").keys ++ [_][]const u8{"JEEVES_DEPUTY"}) |key| if (r.env.get(key)) |value| {
            if (value.len != 0) return r.fail("{s} requires the main operator", .{rc.id});
        };
    }
    const i: ?inst.Instance = if (home != null or r.env.get("JEEVES_HOME") != null or eq(m.str(cmd, "home"), "required")) try inst.resolve(r, home) else null;
    if (tick) return @import("plugin_tick.zig").run(s, i.?, rc, v, out);
    var env = try environment(s, i, rc, dir, v);
    const argv = try std.mem.concat(r.a, []const u8, &.{ &.{try r.path(&.{ rc.root, m.str(v, "entry") })}, args });
    const term = try @import("transport.zig").run(r, argv, null, &env);
    switch (term) {
        .exited => |code| if (code != 0) std.process.exit(code),
        .signal => |sig| std.process.exit(128 + @as(u8, @intCast(@backingInt(sig)))),
        else => return error.PluginTerminated,
    }
}
fn repositoryRoot(r: *R, selected: ?inst.Instance) !?[]const u8 {
    const i = selected orelse return null;
    if (i.config.repositories.root.len == 0) return null;
    return try inst.canonicalFuture(r, try inst.resolvePath(r, i.root, i.config.repositories.root));
}

pub fn environment(s: Store, i: ?inst.Instance, rc: Rc, dir: Dir, v: m.V) !std.process.Environ.Map {
    const r = s.r;
    var env = std.process.Environ.Map.init(r.a);
    try env.put("HOME", r.env.get("HOME").?);
    try env.put("JEEVES_BIN", try std.process.executablePathAlloc(r.io, r.a));
    try env.put("JEEVES_PLUGIN_API", if (v.object.get("api").?.integer == 2) "2" else "1");
    try env.put("JEEVES_PLUGIN_ID", rc.id);
    try env.put("JEEVES_PLUGIN_ROOT", rc.root);
    const repo = try repositoryRoot(r, i);
    inline for (.{ "USER", "LOGNAME", "TMPDIR", "LANG", "TERM", "TZ" }) |key| {
        if (r.env.get(key)) |value| try env.put(key, value);
    }
    var vars = r.env.iterator();
    while (vars.next()) |entry| {
        if (std.mem.startsWith(u8, entry.key_ptr.*, "LC_")) try env.put(entry.key_ptr.*, entry.value_ptr.*);
    }
    const p = try pathEnv(r);
    try env.put("PATH", p);
    const missing = try problems(r, dir, v, p);
    if (missing.len != 0) return r.fail("{s}: {s}", .{ rc.id, missing[0] });
    if (i) |instance| {
        if (store.within(s.root, instance.root) or (repo != null and store.within(s.root, repo.?))) return r.fail("registry overlaps selected project", .{});
        try env.put("JEEVES_HOME", instance.root);
        if (repo) |path| try env.put("JEEVES_REPO_ROOT", path);
        try env.put("JEEVES_PLUGIN_CONFIG", try r.path(&.{ instance.root, "config/plugins", try std.mem.concat(r.a, u8, &.{ rc.id, ".json" }) }));
        const log = if (instance.config.log_dir.len == 0) try instance.state("logs") else try inst.resolvePath(r, instance.root, instance.config.log_dir);
        inline for (.{ .{ "JEEVES_PLUGIN_STATE", instance.config.state_dir }, .{ "JEEVES_PLUGIN_LOG", log } }) |item| {
            const base = try inst.canonicalFuture(r, item[1]);
            const dest = try r.path(&.{ base, "plugins", rc.id });
            if (jobs.overlaps(dest, try jobs.path(s))) return error.OutputOverlapsAuthority;
            if (store.within(dest, rc.root) or store.within(dest, s.root)) return r.fail("plugin output overlaps package storage", .{});
            try @import("state.zig").privateDir(r, base);
            var parent = try Dir.cwd().openDir(r.io, base, .{ .follow_symlinks = false });
            defer parent.close(r.io);
            var namespace = try store.sub(r, parent, "plugins", true);
            defer namespace.close(r.io);
            var private = try store.sub(r, namespace, rc.id, true);
            defer private.close(r.io);
            if ((try private.stat(r.io)).permissions.toMode() & 0o077 != 0) return r.fail("plugin output directory is not private", .{});
            try env.put(item[0], dest);
        }
    }
    return env;
}
pub fn run(r: *R, home: ?[]const u8, args: []const []const u8, machine: bool, out: *std.Io.Writer) !void {
    if (args.len == 0) {
        if (!machine) try out.writeAll(comptime "Default install scope: user. Selection: local > project > user.\n" ++ @import("usage.zig").forCommand(.plugin) ++ "Installed plugins:\n");
        return run(r, home, &.{"list"}, machine, out);
    }
    perform(r, home, args, machine, out) catch |err| {
        const why = try json(r, reason(r, err));
        const op = try json(r, args[0]);
        const subject = try json(r, if (args.len > 1) args[1] else "");
        const parts = .{ op[1 .. op.len - 1], subject[1 .. subject.len - 1], why[1 .. why.len - 1] };
        return if (err == error.Usage) r.usage("plugin {s} {s}: {s}", parts) else r.fail("plugin {s} {s}: {s}", parts);
    };
}
fn perform(r: *R, home: ?[]const u8, args: []const []const u8, machine: bool, out: *std.Io.Writer) !void {
    const options = try @import("cli.zig").pluginScope(r, args);
    const scoped = options.scope != null;
    const scope = options.scope orelse .user;
    const a = options.args;
    const op = a[0];
    const is_run = eq(op, "run");
    if (eq(op, "marketplace")) return markets.run(r, home, a[1..], out, machine);
    if (eq(op, "list") and a.len == 2 and eq(a[1], "--available")) return markets.run(r, home, &.{"list"}, out, machine);
    if (eq(op, "validate") and a.len == 2) {
        var dir = try Dir.cwd().openDir(r.io, a[1], .{ .follow_symlinks = false });
        defer dir.close(r.io);
        if (!try m.present(r, dir, ".claude-plugin/plugin.json") and try m.present(r, dir, ".claude-plugin/marketplace.json")) return emit(out, try markets.parse(r, try m.text(r, dir, ".claude-plugin/marketplace.json"), a[1], ""));
        const v = try m.load(r, dir);
        return emit(out, v);
    }
    if (eq(op, "gc") and a.len == 1) {
        if (home != null) _ = try mainOperator(r, home);
        const counts = try @import("plugin_gc.zig").run(r, home);
        if (machine) return emit(out, counts);
        return out.print("Removed {d} package trees, {d} staging directories, {d} snapshots and {d} closed receipts.\n", .{ counts.trees, counts.stages, counts.snapshots, counts.receipts });
    }
    if (eq(op, "resolve")) {
        if (home == null or a.len != 4 or !m.name(a[1], true) or !store.digest(a[2]) or (!eq(a[3], "launched") and !eq(a[3], "abandoned"))) return r.usage("expected --home PATH plugin resolve ID RUN_KEY {{launched|abandoned}}", .{});
        const i = try mainOperator(r, home);
        var s = try Store.open(r, home, false);
        defer s.close();
        const rec = try @import("plugin_worker_job.zig").resolve(s, i, a[1], a[2], eq(a[3], "launched"));
        if (machine) return emit(out, .{ .id = rec.id, .run_key = rec.run_key, .resolution = a[3] });
        return out.print("{s} {s}: {s}\n", .{ rec.id, rec.run_key, a[3] });
    }
    if (eq(op, "schedule")) {
        if (a.len != 3 or !(eq(a[1], "enable") or eq(a[1], "disable"))) return r.usage("expected --home PATH plugin schedule enable|disable ID", .{});
        return setEnabled(r, home, a[1..], out, machine);
    }
    if (eq(op, "enable") or eq(op, "disable")) {
        if (home != null) return r.usage("use jeeves --home {s} plugin schedule {s} {s} for background work", .{ home.?, op, if (a.len > 1) a[1] else "ID" });
        if (a.len != 2) return r.usage("expected plugin {s} ID", .{op});
        var s = try Store.open(r, null, false);
        defer s.close();
        const lock = try s.lock(a[1]);
        defer lock.close(r.io);
        var rc = try s.atOrBelow(a[1], scope);
        try s.select(scope, true);
        const enabled = eq(op, "enable");
        try s.setMask(rc.id, enabled);
        rc.session_enabled = enabled;
        rc.session_scope = scope;
        if (machine) return emit(out, rc);
        return out.print("{s}: session {s}d; reload the host session\n", .{ rc.id, op });
    }
    if (eq(op, "link") and a.len == 2) {
        const root = try r.realPath(a[1]);
        var dir = try Dir.cwd().openDir(r.io, root, .{ .follow_symlinks = false });
        defer dir.close(r.io);
        const v = try m.load(r, dir);
        const rc = Rc{ .operation = .link, .id = m.str(v, "id"), .version = m.str(v, "version"), .source = root, .root = root, .unsupported = try m.unsupportedNames(r, v) };
        var s = try Store.open(r, home, true);
        defer s.close();
        const lock = try s.lock(rc.id);
        defer lock.close(r.io);
        if (try s.get(rc.id)) |old| if (old.active) return r.fail("{s} is already active", .{rc.id});
        if (store.within(root, s.root) or store.within(s.root, root)) return r.fail("development directory overlaps registry", .{});
        try confirmPackage(r, rc, v, null);
        const approved = try json(r, v);
        if (!eq(try r.realPath(root), root) or !eq(approved, try json(r, try manifest(r, dir, rc)))) return r.fail("package changed during confirmation", .{});
        try s.save(rc);
        return mutation(out, rc, machine);
    }
    if (eq(op, "update") and a.len == 2) {
        var s = try Store.open(r, home, false);
        defer s.close();
        try s.select(scope, false);
        const rc = try s.active(a[1]);
        if (rc.digest == null) return r.fail("cannot update a development link", .{});
        const selection = if (rc.marketplace) |name| try markets.resolve(r, home, rc.id, name) else null;
        if (selection) |sel| if (!eq(sel.entry.repo orelse sel.catalog.origin, rc.source) or !eq(sel.catalog.origin, rc.catalog_origin orelse "") or !eq(sel.entry.subdir, rc.subdir)) return r.fail("catalog entry changed origin; uninstall and review a new installation instead", .{});
        const next = try @import("plugin_archive.zig").register(r, home, if (rc.marketplace == null and @import("plugin_release.zig").parse(rc.source) != null) @import("plugin_release.zig").official(rc.id) orelse rc.source else rc.source, null, rc.id, scope, selection, true);
        return mutation(out, next, machine);
    }
    if (eq(op, "install") or eq(op, "upgrade")) {
        const up = eq(op, "upgrade");
        const n: usize = if (up) 3 else 2;
        if ((a.len != n and (a.len != n + 2 or !eq(a[n], "--sha256"))) or (up and !m.name(a[1], true))) return r.usage("expected install SOURCE or upgrade ID SOURCE [--sha256 HEX]", .{});
        const src = a[n - 1];
        const selection = if (std.mem.indexOfScalar(u8, src, '@')) |at| if (m.name(src[0..at], true) and m.name(src[at + 1 ..], true)) try markets.resolve(r, home, src[0..at], src[at + 1 ..]) else null else null;
        const rc = try @import("plugin_archive.zig").register(r, home, src, if (a.len > n) a[n + 1] else null, if (up) a[1] else null, scope, selection, false);
        return mutation(out, rc, machine);
    }
    const discover = eq(op, "discover-skills") and a.len == 1;
    const is_list = discover or (eq(op, "list") or eq(op, "status")) and a.len == 1;
    const is_info = (eq(op, "info") or eq(op, "status")) and a.len == 2;
    const remove = (eq(op, "remove") or eq(op, "uninstall")) and a.len == 2;
    if (!is_list and !is_info and !remove and !(is_run and a.len >= 3)) return r.usage("invalid plugin operation or arguments", .{});
    if (!is_list and !m.name(a[1], true)) return r.usage("invalid plugin ID", .{});
    var s = Store.open(r, home, false) catch |err| {
        if (err == error.FileNotFound and is_list) {
            if (machine) try out.writeAll("[]\n");
            return;
        }
        return err;
    };
    defer s.close();
    if (is_list) {
        var rows: std.ArrayList(Info) = .empty;
        var seen = std.StringHashMap(void).init(r.a);
        for (@import("plugin_scope.zig").precedence) |layer| {
            if (scoped and scope != layer) continue;
            s.select(layer, false) catch |err| if (err == error.FileNotFound) continue else return err;
            for (try listing(s)) |row| if (!(try seen.getOrPut(row.receipt.id)).found_existing) try rows.append(r.a, row);
        }
        for (rows.items) |*row| {
            const selected = try s.atOrBelow(row.receipt.id, if (scoped) scope else .local);
            row.receipt.session_enabled = selected.session_enabled;
            row.receipt.session_scope = selected.session_scope;
        }
        std.mem.sort(Info, rows.items, {}, less);
        if (discover) {
            for (rows.items) |row| {
                if (!row.receipt.session_enabled or row.problems.len != 0) continue;
                if (row.manifest) |v| for (m.list(v, "skills")) |item| {
                    try out.print("Available Jeeves skill: `jeeves skill show {s}/{s}`\n", .{ row.receipt.id, m.str(item, "name") });
                };
            }
            return;
        }
        if (machine) return emit(out, rows.items);
        for (rows.items) |x| try human(out, x);
        return;
    }
    if (remove) {
        try s.select(scope, false);
        const lock = try s.lock(a[1]);
        defer lock.close(r.io);
        const own = try s.get(a[1]);
        if (own == null or !own.?.active) {
            if (try s.mask(a[1]) == null) return r.fail("no installation or session override at this scope", .{});
            try s.setMask(a[1], null);
            return emit(out, .{ .id = a[1], .removed_session_override = scope });
        }
        var rc = own.?;
        rc.operation = .remove;
        rc.active = false;
        rc.previous_digest = null;
        if (!try s.anotherSelection(rc.id)) try @import("skill_install.zig").removePluginLoaders(r, rc.id);
        try s.setMask(rc.id, null);
        try s.save(rc);
        return mutation(out, rc, machine);
    }
    const rc = if (scoped) blk: {
        try s.select(scope, false);
        _ = try s.active(a[1]);
        break :blk try s.atOrBelow(a[1], scope);
    } else try s.effective(a[1]);
    if (is_run and !rc.session_enabled) return r.fail("plugin disabled for this session", .{});
    if (is_run) return execute(s, home, rc, a[2..], out);
    const x = try info(s, rc);
    if (machine) return emit(out, x);
    try human(out, x);
    if (x.manifest) |v| try emit(out, v);
}
pub fn asset(r: *R, command: []const u8, verb: []const u8, qualified: []const u8, home: ?[]const u8, out: *std.Io.Writer) !void {
    const slash = std.mem.indexOfScalar(u8, qualified, '/').?;
    const id = qualified[0..slash];
    const name = qualified[slash + 1 ..];
    if (!m.name(id, true) or !m.name(name, false)) return r.usage("expected ID/NAME", .{});
    const show = eq(verb, "show");
    const action = std.meta.stringToEnum(@import("skill_install.zig").Action, verb);
    if (!show and (!eq(command, "skill") or action == null)) return r.usage("unknown qualified asset operation", .{});
    var s = try Store.open(r, home, false);
    defer s.close();
    const lock = if (!show and action.? != .status) try s.lock(id) else null;
    defer if (lock) |f| f.close(r.io);
    const rc = try s.effective(id);
    if (!rc.session_enabled and (show or action.? == .setup)) return r.fail("plugin disabled for this session", .{});
    var dir = try s.tree(rc);
    defer dir.close(r.io);
    const v = try manifest(r, dir, rc);
    const p = for (m.list(v, if (eq(command, "skill")) "skills" else "prompts")) |x| {
        if (eq(name, m.str(x, "name"))) break m.str(x, "file");
    } else return r.fail("undeclared {s}: {s}", .{ command, qualified });
    if (!show) return @import("skill_install.zig").plugin(r, action.?, id, name, out);
    const bytes = try m.text(r, dir, p);
    const i = if (home != null) try inst.resolve(r, home) else null;
    const repo = try repositoryRoot(r, i);
    var rendered: std.Io.Writer.Allocating = .init(r.a);
    var pos: usize = 0;
    while (pos < bytes.len) {
        const start = std.mem.indexOfScalarPos(u8, bytes, pos, '{') orelse bytes.len;
        try rendered.writer.writeAll(bytes[pos..start]);
        pos = start;
        if (pos == bytes.len) break;
        const keys = [_][]const u8{ "{{plugin_id}}", "{{plugin_root}}", "{{home}}", "{{repo_root}}" };
        const values = [_][]const u8{ id, rc.root, if (i) |instance| instance.root else "", repo orelse "" };
        for (keys, values, 0..) |key, value, n| {
            if ((n < 2 or value.len != 0) and std.mem.startsWith(u8, bytes[pos..], key)) {
                try rendered.writer.writeAll(value);
                pos += key.len;
                break;
            }
        } else {
            try rendered.writer.writeByte('{');
            pos += 1;
        }
        if (rendered.written().len > m.limit) return r.fail("rendered asset exceeds 64 KiB: {s}", .{qualified});
    }
    if (rendered.written().len > m.limit) return r.fail("rendered asset exceeds 64 KiB: {s}", .{qualified});
    try out.writeAll(rendered.written());
}
fn mainOperator(r: *R, home: ?[]const u8) !inst.Instance {
    for (@import("worker_intercom.zig").keys ++ [_][]const u8{"JEEVES_DEPUTY"}) |k| if (r.env.get(k)) |value| {
        if (value.len != 0) return r.fail("plugin operation requires the main operator", .{});
    };
    const i = try inst.resolve(r, home);
    if (i.deputy.len != 0) return r.fail("plugin operation requires the main operator", .{});
    return i;
}
fn setEnabled(r: *R, home: ?[]const u8, args: []const []const u8, out: *std.Io.Writer, machine: bool) !void {
    if (home == null or args.len != 2 or !m.name(args[1], true)) return r.usage("expected --home PATH plugin schedule {s} ID", .{args[0]});
    _ = try mainOperator(r, home);
    var s = try Store.open(r, home, false);
    defer s.close();
    const lock = try s.lock(args[1]);
    defer lock.close(r.io);
    const enabled = eq(args[0], "enable");
    var dir = try jobs.directory(s, args[1], true);
    defer dir.close(r.io);
    if (enabled) {
        const rc = try s.effective(args[1]);
        const generation = rc.generation orelse return r.fail("mutable plugin links cannot run hooks", .{});
        var tree = try s.tree(rc);
        defer tree.close(r.io);
        if (m.list(try manifest(r, tree, rc), "hooks").len == 0) return r.fail("undeclared watch.tick", .{});
        try jobs.write(s, dir, "enabled.json", generation);
    } else {
        dir.deleteFile(r.io, "enabled.json") catch |e| if (e != error.FileNotFound) return e;
        try jobs.sync(s, dir);
    }
    if (machine) return emit(out, .{ .id = args[1], .enabled = enabled });
    try out.print("{s}: background work {s}\n", .{ args[1], if (enabled) "enabled" else "disabled" });
}
fn mutation(out: *std.Io.Writer, rc: Rc, machine: bool) !void {
    if (machine) return emit(out, rc);
    for (rc.unsupported) |component| try out.print("unsupported: {f}\n", .{std.json.fmt(component, .{ .escape_unicode = true })});
    try out.print("{s} {s} {s} {f} {s}\n", .{ rc.id, @tagName(rc.operation), rc.version, std.json.fmt(rc.source, .{ .escape_unicode = true }), rc.digest orelse "linked" });
}
