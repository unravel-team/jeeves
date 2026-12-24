// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Runtime = @import("runtime.zig").Runtime;
const Instance = @import("instance.zig").Instance;
const Check = @import("doctor.zig").Check;
const fix = "Review and install your own policy; see docs/permissions.md. Jeeves never installs policy.";

fn json(r: *Runtime, path: []const u8) ?std.json.Value {
    const bytes = (r.read(path) catch return null) orelse return null;
    const value = r.json(std.json.Value, bytes) catch return null;
    return if (value == .object) value else null;
}
fn field(v: std.json.Value, key: []const u8) std.json.Value {
    return if (v == .object) v.object.get(key) orelse .null else .null;
}
fn string(v: std.json.Value) []const u8 {
    return if (v == .string) v.string else "";
}
fn items(v: std.json.Value) []std.json.Value {
    return if (v == .array) v.array.items else &.{};
}
fn regular(r: *Runtime, path: []const u8) bool {
    const st = std.Io.Dir.cwd().statFile(r.io, path, .{}) catch return false;
    return st.kind == .file;
}
fn extension(r: *Runtime, path: []const u8) !bool {
    if (regular(r, path) and (std.mem.endsWith(u8, path, ".ts") or std.mem.endsWith(u8, path, ".js"))) return true;
    if (json(r, try r.path(&.{ path, "package.json" }))) |manifest| {
        for (items(field(field(manifest, "pi"), "extensions"))) |entry| if (regular(r, try r.path(&.{ path, string(entry) }))) return true;
        return false;
    }
    return regular(r, try r.path(&.{ path, "index.ts" })) or regular(r, try r.path(&.{ path, "index.js" }));
}
fn safety(r: *Runtime, root: []const u8) !?[]const u8 {
    const settings_path = try r.path(&.{ root, "settings.json" });
    const settings = json(r, settings_path) orelse missing: {
        if (regular(r, settings_path)) return null;
        break :missing std.json.Value{ .object = .{} };
    };
    const extensions = items(field(settings, "extensions"));
    for (extensions) |e| {
        const path = string(e);
        if (std.mem.startsWith(u8, path, "!") or std.mem.startsWith(u8, path, "-")) return null;
    }
    const dirpath = try r.path(&.{ root, "extensions" });
    if (std.Io.Dir.cwd().openDir(r.io, dirpath, .{ .iterate = true })) |opened| {
        var dir = opened;
        defer dir.close(r.io);
        var it = dir.iterate();
        while (try it.next(r.io)) |entry| {
            if (std.mem.indexOf(u8, entry.name, "damage-control") == null) continue;
            const path = try r.path(&.{ dirpath, entry.name });
            if (try extension(r, path)) return path;
        }
    } else |_| {}
    for (extensions) |e| {
        const path = string(e);
        if (std.mem.indexOf(u8, path, "damage-control") == null) continue;
        const resolved = try @import("instance.zig").resolvePath(r, root, path);
        if (try extension(r, resolved)) return resolved;
    }
    for (items(field(settings, "packages"))) |pkg| {
        const source = if (pkg == .string) pkg.string else source: {
            if (pkg != .object or pkg.object.contains("extensions")) continue;
            break :source string(field(pkg, "source"));
        };
        const path = if (std.mem.eql(u8, source, "git:github.com/ghoseb/pi-damage-control")) try r.path(&.{ root, "git/github.com/ghoseb/pi-damage-control" }) else if (std.mem.eql(u8, source, "npm:@ghoseb/pi-damage-control") or std.mem.startsWith(u8, source, "npm:@ghoseb/pi-damage-control@")) try r.path(&.{ root, "npm/node_modules/@ghoseb/pi-damage-control" }) else if (std.mem.indexOf(u8, source, "damage-control") != null and !std.mem.startsWith(u8, source, "git:") and !std.mem.startsWith(u8, source, "npm:")) try @import("instance.zig").resolvePath(r, root, source) else continue;
        if (try extension(r, path)) return path;
    }
    return null;
}
fn agyPreToolUse(hooks: std.json.Value) bool {
    if (hooks != .object) return false;
    var it = hooks.object.iterator();
    while (it.next()) |entry| {
        const spec = entry.value_ptr.*;
        if (spec != .object) continue;
        if (spec.object.get("enabled")) |enabled| if (enabled == .bool and !enabled.bool) continue;
        if (items(field(spec, "PreToolUse")).len > 0) return true;
    }
    return false;
}
fn agyCheck(r: *Runtime, home: []const u8, i: ?Instance) !Check {
    var check: Check = .{ .name = "Antigravity (agy) permission rules", .optional = true, .fix = fix, .detail = "no PreToolUse hooks or CLI settings found in user or selected-home agy configuration" };
    var hook_paths: std.array_list.Managed([]const u8) = .init(r.a);
    try hook_paths.append(try r.path(&.{ home, ".gemini/config/hooks.json" }));
    if (i) |selected| try hook_paths.append(try r.path(&.{ selected.root, ".agents/hooks.json" }));
    for (hook_paths.items) |path| {
        const hooks = json(r, path) orelse continue;
        if (agyPreToolUse(hooks)) {
            check.ok = true;
            check.detail = try std.fmt.allocPrint(r.a, "PreToolUse hook found: {s}; coverage, trust and enforcement not verified", .{path});
            return check;
        }
    }
    const app_data = r.env.get("ANTIGRAVITY_APP_DATA_DIR") orelse try r.path(&.{ home, ".gemini/antigravity-cli" });
    const settings_path = try r.path(&.{ app_data, "settings.json" });
    if (json(r, settings_path)) |settings| {
        var kind: []const u8 = "";
        for ([_][]const u8{ "sandbox", "mode", "permissions", "hooks" }) |key| {
            if (settings.object.contains(key)) {
                kind = try std.fmt.allocPrint(r.a, "{s} setting", .{key});
                break;
            }
        }
        if (kind.len > 0) {
            check.ok = true;
            check.detail = try std.fmt.allocPrint(r.a, "{s} found: {s}; coverage, trust and enforcement not verified", .{ kind, settings_path });
        }
    }
    if (i == null and !check.ok) check.detail = try std.mem.concat(r.a, u8, &.{ check.detail, "; no valid selected home: project hooks not checked" });
    return check;
}
pub fn checks(r: *Runtime, i: ?Instance) ![]const Check {
    const home = r.env.get("HOME") orelse "";
    const ag = @import("agents.zig");
    const agent = try @import("instance.zig").resolvePath(r, home, r.env.get("PI_CODING_AGENT_DIR") orelse ".pi/agent");
    var result: std.array_list.Managed(Check) = .init(r.a);
    const pi_used = if (i) |selected| ag.usesProgram(selected.config, "pi") else ag.defaultUses("pi");
    const claude_used = if (i) |selected| ag.usesProgram(selected.config, "claude") else ag.defaultUses("claude");
    const agy_used = if (i) |selected| ag.usesProgram(selected.config, "agy") else ag.defaultUses("agy");
    var blocked = false;
    if (pi_used) {
        var worker: Check = .{ .name = "worker safety extension", .optional = true, .fix = fix, .detail = "no recognized Pi damage-control installation found; equivalents need manual review" };
        const roots = [_][]const u8{ agent, if (i) |selected| try r.path(&.{ selected.root, ".pi" }) else agent };
        for (roots) |root| if (try safety(r, root)) |evidence| {
            worker.ok = true;
            worker.detail = try std.fmt.allocPrint(r.a, "damage-control files found: {s}; loading and enforcement not verified", .{evidence});
            break;
        };
        try result.append(worker);
    }
    if (claude_used) {
        var manager: Check = .{ .name = "Claude Code permission rules", .optional = true, .fix = fix, .detail = "no permission rules, modes, or PreToolUse hook keys found in user or selected-home settings" };
        var paths: std.array_list.Managed([]const u8) = .init(r.a);
        try paths.append(try r.path(&.{ r.env.get("CLAUDE_CONFIG_DIR") orelse try r.path(&.{ home, ".claude" }), "settings.json" }));
        if (i) |selected| {
            try paths.append(try r.path(&.{ selected.root, ".claude/settings.json" }));
            try paths.append(try r.path(&.{ selected.root, ".claude/settings.local.json" }));
        }
        try paths.append("/Library/Application Support/ClaudeCode/managed-settings.json");
        for (paths.items) |path| {
            const settings = json(r, path) orelse continue;
            for ([_][]const u8{ "allowManagedHooksOnly", "disableAllHooks" }) |key| {
                const value = field(settings, key);
                if (value == .bool and value.bool) blocked = true;
            }
            const permissions = field(settings, "permissions");
            var kind: []const u8 = "";
            for ([_][]const u8{ "allow", "ask", "deny" }) |name| for (items(field(permissions, name))) |rule| {
                if (std.mem.trim(u8, string(rule), " \t\r\n").len > 0) kind = "allow/ask/deny rules";
            };
            if (kind.len == 0) {
                if (settings.object.contains("autoMode")) kind = "autoMode key" else if (permissions == .object and permissions.object.contains("defaultMode")) kind = "permissions.defaultMode key" else {
                    const hooks = field(settings, "hooks");
                    if (hooks == .object and hooks.object.contains("PreToolUse")) kind = "PreToolUse hook key";
                }
            }
            if (!manager.ok and kind.len > 0) {
                manager.ok = true;
                manager.detail = try std.fmt.allocPrint(r.a, "{s} found: {s}; coverage, trust and enforcement not verified", .{ kind, path });
            }
        }
        if (i == null) manager.detail = try std.mem.concat(r.a, u8, &.{ manager.detail, "; no valid selected home: project settings not checked" });
        try result.append(manager);
    }
    if (agy_used) try result.append(try agyCheck(r, home, i));
    if (i) |selected| {
        const exe = try std.process.executablePathAlloc(r.io, r.a);
        const reachable = if (std.Io.Dir.cwd().access(r.io, exe, .{ .execute = true })) true else |_| false;
        try result.append(.{
            .name = "Jeeves guard hooks",
            .optional = true,
            .ok = reachable and !blocked,
            .detail = try std.mem.concat(r.a, u8, &.{
                if (selected.config.guard_enforce) "enforce" else "audit only",
                if (!reachable) "; guard executable unreachable" else "",
                if (blocked) "; Claude session hooks restricted by settings" else if (claude_used) "; Claude --settings" else "",
                if (agy_used) "; agy --add-dir hook discovery unverified" else "",
                if (pi_used) "; Pi tool_call" else "",
                "; session loading not verified",
            }),
            .fix = "Review operator policy and check jeeves guard report after a session.",
        });
    }
    return result.items;
}
