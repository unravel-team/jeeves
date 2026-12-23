// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Runtime = @import("runtime.zig").Runtime;
const process = @import("process.zig");

pub const Config = struct {
    guard_enforce: bool = false,
    agents: struct { manager: @import("agents.zig").Agent = .{}, deputy: @import("agents.zig").Agent = .{}, worker: @import("agents.zig").Agent = .{}, reviewer: @import("agents.zig").Agent = .{}, watchdog: @import("agents.zig").Agent = .{} } = .{},
    terminal: struct { backend: []const u8 = "", session_label: ?[]const u8 = null, manager_tab: ?[]const u8 = null, deputy_tab_prefix: ?[]const u8 = null, app: ?[]const u8 = null } = .{},
    repositories: struct { root: []const u8 = "" } = .{},
    memory: struct { skill_path: []const u8 = "" } = .{},
    state_dir: []const u8 = "",
    log_dir: []const u8 = "",
    operator: struct { name: []const u8 = "" } = .{},
    identity: struct { name: []const u8 = "Jeeves", actor: []const u8 = "jeeves", session_id: []const u8 = "" } = .{},
    rex: struct { session_label: []const u8 = "Jeeves", manager_tab: []const u8 = "Jeeves agent", deputy_tab_prefix: []const u8 = "Jeeves deputy: ", app: []const u8 = "Rex" } = .{},
    tools: struct { jj: []const u8 = "", git: []const u8 = "", rex: []const u8 = "", br: []const u8 = "", claude: []const u8 = "", pi: []const u8 = "", agy: []const u8 = "" } = .{},
    watch: struct { interval_seconds: ?f64 = null } = .{},
    watchdog: struct { interval_seconds: ?f64 = null } = .{},
    restart: struct { timeout_seconds: ?f64 = null } = .{},
    startup: struct { grace_seconds: ?f64 = null } = .{},
};
pub const Instance = struct {
    r: *Runtime,
    root: []const u8,
    config: Config,
    base_state: []const u8,
    deputy: []const u8 = "",
    main_actor: []const u8,
    main_name: []const u8,
    main_session_id: []const u8 = "",
    main_manager_tab: []const u8,

    pub fn state(i: Instance, name: []const u8) ![]const u8 {
        return i.r.path(&.{ i.config.state_dir, name });
    }
    pub fn command(i: Instance, tool: []const u8, args: []const []const u8) ![]const u8 {
        return process.command(i.r, i.root, try std.mem.concat(i.r.a, []const u8, &.{ &.{tool}, args }));
    }
};
pub fn validDeputy(r: *Runtime, name: []const u8) !void {
    if (name.len >= 1 and name.len <= 32 and name[0] >= 'a' and name[0] <= 'z') {
        for (name) |c| {
            if (!(c >= 'a' and c <= 'z') and !std.ascii.isDigit(c) and c != '-') return r.fail("invalid deputy name: use 1–32 lowercase letters, digits or hyphens, starting with a letter", .{});
        }
        return;
    }
    return r.fail("invalid deputy name: use 1–32 lowercase letters, digits or hyphens, starting with a letter", .{});
}
pub fn validSeconds(value: f64) bool {
    return std.math.isFinite(value) and value >= 0 and value < 9223372036.854776;
}
fn expand(r: *Runtime, s: []const u8) ![]const u8 {
    if (std.mem.eql(u8, s, "~")) return r.env.get("HOME") orelse "";
    if (std.mem.startsWith(u8, s, "~/")) return r.path(&.{ r.env.get("HOME") orelse "", s[2..] });
    return s;
}
pub fn resolvePath(r: *Runtime, root: []const u8, s: []const u8) ![]const u8 {
    return r.path(&.{ root, try expand(r, s) });
}
pub fn canonicalFuture(r: *Runtime, path: []const u8) ![]const u8 {
    var ancestor = path;
    while (true) {
        const resolved = std.Io.Dir.cwd().realPathFileAlloc(r.io, ancestor, r.a) catch |err| switch (err) {
            error.FileNotFound => {
                const parent = std.fs.path.dirname(ancestor) orelse return err;
                if (std.mem.eql(u8, parent, ancestor)) return err;
                ancestor = parent;
                continue;
            },
            else => return r.failPath("lstat", ancestor, err),
        };
        return r.path(&.{ resolved, std.mem.trimStart(u8, path[ancestor.len..], "/") });
    }
}
pub fn selectedHome(r: *Runtime, home: ?[]const u8) !?Instance {
    if (home == null and r.env.get("JEEVES_HOME") == null) {
        var path: []const u8 = try std.process.currentPathAlloc(r.io, r.a);
        while (true) {
            if (@import("vcs.zig").exists(.{ .r = r, .root = path, .config = .{}, .base_state = "", .main_actor = "", .main_name = "", .main_manager_tab = "" }, try r.path(&.{ path, "config/jeeves.json" }))) break;
            const parent = std.fs.path.dirname(path) orelse path;
            if (std.mem.eql(u8, parent, path)) {
                _ = std.Io.Dir.cwd().statFile(r.io, try r.path(&.{ r.env.get("HOME") orelse "", "jeeves" }), .{ .follow_symlinks = false }) catch |err| switch (err) {
                    error.FileNotFound => return null,
                    else => return err,
                };
                break;
            }
            path = parent;
        }
    }
    return try resolve(r, home);
}

pub fn resolve(r: *Runtime, selection_: ?[]const u8) !Instance {
    var selection = selection_ orelse r.env.get("JEEVES_HOME");
    if (selection == null) {
        var p: []const u8 = try std.process.currentPathAlloc(r.io, r.a);
        while (true) {
            const marker = try r.path(&.{ p, "config/jeeves.json" });
            _ = std.Io.Dir.cwd().statFile(r.io, marker, .{ .follow_symlinks = false }) catch |err| switch (err) {
                error.FileNotFound => {
                    const parent = std.fs.path.dirname(p) orelse p;
                    if (std.mem.eql(u8, p, parent)) {
                        selection = try r.path(&.{ r.env.get("HOME") orelse "", "jeeves" });
                        _ = std.Io.Dir.cwd().statFile(r.io, try r.path(&.{ selection.?, "config/jeeves.json" }), .{}) catch return r.fail("select a Jeeves home with --home PATH or JEEVES_HOME (no home at ~/jeeves)", .{});
                        break;
                    }
                    p = parent;
                    continue;
                },
                else => return r.failPath("lstat", marker, err),
            };
            selection = p;
            break;
        }
    }
    if (std.mem.trim(u8, selection.?, " \t\r\n").len == 0) return r.fail("Jeeves home selection is empty", .{});
    const selected_path = try expand(r, selection.?);
    const root = r.realPath(selected_path) catch |err| return r.fail("invalid Jeeves home: {s}", .{r.diagnostic orelse @import("errors.zig").reason(err)});
    const config_path = try r.path(&.{ root, "config/jeeves.json" });
    const stat = std.Io.Dir.cwd().statFile(r.io, config_path, .{}) catch |err| return r.fail("invalid Jeeves home config: {s}", .{try r.pathError("stat", config_path, err)});
    if (stat.kind != .file) return r.fail("home configuration must be a regular file", .{});
    const bytes = (try r.read(config_path)).?;
    const raw = r.json(std.json.Value, bytes) catch return r.fail("invalid home configuration: {s}", .{config_path});
    if (raw != .object) return r.fail("invalid home configuration: {s}", .{config_path});
    if (raw.object.contains("remote")) return r.fail("remote configuration is environment-only: use JEEVES_HOST, JEEVES_REMOTE_BIN and JEEVES_HOME", .{});
    var c = r.json(Config, bytes) catch return r.fail("invalid home configuration: {s}", .{config_path});
    inline for (.{ "session_label", "manager_tab", "deputy_tab_prefix", "app" }) |field| {
        if (@field(c.terminal, field)) |setting| @field(c.rex, field) = setting;
    }
    try @import("agents.zig").resolve(r, &c);
    if (c.state_dir.len == 0) return r.fail("state_dir is required", .{});
    c.state_dir = try canonicalFuture(r, try resolvePath(r, root, c.state_dir));
    if (std.mem.eql(u8, root, c.state_dir) or (std.mem.startsWith(u8, c.state_dir, root) and c.state_dir.len > root.len and c.state_dir[root.len] == '/')) return r.fail("state_dir must be outside the Jeeves home directory", .{});
    if (c.log_dir.len != 0) c.log_dir = try resolvePath(r, root, c.log_dir);
    inline for (@typeInfo(@TypeOf(c.tools)).@"struct".field_names) |field| {
        const tool = &@field(c.tools, field);
        if (tool.len == 0) tool.* = try process.lookPath(r, field);
        if (std.mem.indexOfScalar(u8, tool.*, '/') != null) tool.* = try resolvePath(r, root, tool.*);
    }
    inline for (.{ .{ "watch", "interval_seconds" }, .{ "watchdog", "interval_seconds" }, .{ "restart", "timeout_seconds" }, .{ "startup", "grace_seconds" } }) |fields| {
        if (@field(@field(c, fields[0]), fields[1])) |value| if (!validSeconds(value)) return r.fail("{s}.{s} must be finite non-negative seconds within duration range", .{ fields[0], fields[1] });
    }
    // Explicit empty identity/default fields have the same meaning as omission.
    const defaults: Config = .{};
    inline for (.{ "identity", "rex" }) |section| inline for (@typeInfo(@TypeOf(@field(c, section))).@"struct".field_names) |field| {
        if (@field(@field(c, section), field).len == 0) @field(@field(c, section), field) = @field(@field(defaults, section), field);
    };
    const i: Instance = .{ .r = r, .root = root, .config = c, .base_state = c.state_dir, .main_actor = c.identity.actor, .main_name = c.identity.name, .main_session_id = c.identity.session_id, .main_manager_tab = c.rex.manager_tab };
    const deputy = r.env.get("JEEVES_DEPUTY") orelse "";
    return if (deputy.len != 0) deputyScope(i, deputy) else i;
}
pub fn deputyScope(main: Instance, deputy: []const u8) !Instance {
    var i = main;
    const r = i.r;
    const c = main.config;
    try validDeputy(r, deputy);
    i.deputy = deputy;
    i.config.state_dir = try r.path(&.{ i.base_state, "deputies", deputy });
    i.config.identity.actor = try std.fmt.allocPrint(r.a, "{s}-{s}", .{ c.identity.actor, deputy });
    i.config.identity.name = try std.fmt.allocPrint(r.a, "{s}-{s}", .{ c.identity.name, deputy });
    if (c.identity.session_id.len != 0) i.config.identity.session_id = try std.fmt.allocPrint(r.a, "{s}-deputy-{s}", .{ c.identity.session_id, deputy });
    i.config.rex.manager_tab = try std.mem.concat(r.a, u8, &.{ c.rex.deputy_tab_prefix, deputy });
    return i;
}
