// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const spring = @import("spring_clean.zig");
const walk = @import("spring_walk.zig");
const V = spring.V;
const field = spring.field;
const string = spring.string;
const MCP = struct {
    s: *spring.Scan,
    rows: std.array_list.Managed(V),
    identities: std.StringHashMap(usize),
    seen: std.StringHashMap(void),
    fn servers(m: *MCP, v: V, path: []const u8, scope: []const u8) anyerror!void {
        const i = m.s.i;
        for ([_][]const u8{ "mcpServers", "mcp_servers" }) |name| {
            const servers_ = field(v, name);
            if (servers_ != .object) continue;
            for (try spring.keys(i, servers_.object)) |server| {
                const cfg = servers_.object.get(server).?;
                if (cfg != .object) continue;
                const canonical = try canonicalJSON(i, cfg);
                const identity = try std.mem.concat(i.r.a, u8, &.{ try @import("spring_usage.zig").serverName(m.s, server), ":", canonical });
                const source = .{ .file = path, .scope = scope };
                if (m.identities.get(identity)) |n| {
                    const row = &m.rows.items[n];
                    try row.object.getPtr("sources").?.array.append(try spring.maps.value(i, source));
                    const names = &row.object.getPtr("names").?.array;
                    var found = false;
                    for (names.items) |item| {
                        if (std.mem.eql(u8, string(item), server)) found = true;
                    }
                    if (!found) try names.append(.{ .string = server });
                    continue;
                }
                try m.identities.put(identity, m.rows.items.len);
                var row = try spring.maps.value(i, .{ .name = server, .names = &[_][]const u8{server}, .sources = &.{source}, .flags = @as([]const []const u8, &.{}) });
                const command = string(field(cfg, "command"));
                if (command.len > 0) {
                    const p = try spring.program(m.s, command);
                    try spring.maps.put(i, &row, "command", p.path);
                    try spring.maps.put(i, &row, "command_exists", p.exists);
                    if (!p.exists) try spring.appendFlag(i, &row, "command_missing");
                }
                const url = string(field(cfg, "url"));
                if (url.len > 0) try spring.maps.put(i, &row, "url", try endpoint(i, url));
                try m.rows.append(row);
            }
        }
        const projects = field(v, "projects");
        if (projects == .object) for (try spring.keys(i, projects.object)) |name| {
            const p = projects.object.get(name).?;
            if (p == .object) try m.servers(p, path, name);
        };
    }
    fn read(m: *MCP, path: []const u8) !void {
        if (m.seen.contains(path)) return;
        try m.seen.put(path, {});
        if (try m.s.jsonFile(path)) |v| try m.servers(v, path, "global_or_file");
    }
    fn repo(m: *MCP, e: spring.Entry) !void {
        if (e.stat.kind != .file or !repoDepth(m.s, e.path)) return;
        const parent = std.fs.path.basename(std.fs.path.dirname(e.path).?);
        if (std.mem.eql(u8, e.name, ".mcp.json") or std.mem.eql(u8, e.name, "mcp.json") or (std.mem.eql(u8, e.name, "mcp_config.json") and std.mem.eql(u8, parent, ".agents")) or ((std.mem.eql(u8, e.name, "settings.json") or std.mem.eql(u8, e.name, "settings.local.json")) and std.mem.eql(u8, parent, ".claude"))) try m.read(e.path);
    }
};
fn canonicalJSON(i: spring.Instance, v: V) anyerror![]const u8 {
    var sorted = v;
    if (v == .object) {
        sorted = .{ .object = .empty };
        for (try spring.keys(i, v.object)) |name| {
            const child = try i.r.json(V, try canonicalJSON(i, v.object.get(name).?));
            try sorted.object.put(i.r.a, name, child);
        }
    }
    if (v == .array) {
        sorted = .{ .array = .init(i.r.a) };
        for (v.array.items) |item| try sorted.array.append(try i.r.json(V, try canonicalJSON(i, item)));
    }
    return std.json.Stringify.valueAlloc(i.r.a, sorted, .{});
}
fn endpoint(i: spring.Instance, url: []const u8) ![]const u8 {
    const at = std.mem.indexOf(u8, url, "://") orelse return "[invalid URL omitted]";
    const scheme = url[0..at];
    if (scheme.len == 0) return "[invalid URL omitted]";
    const rest = url[at + 3 ..];
    const end = std.mem.indexOfAny(u8, rest, "/?#") orelse rest.len;
    var authority = rest[0..end];
    if (std.mem.lastIndexOfScalar(u8, authority, '@')) |p| authority = authority[p + 1 ..];
    return std.mem.concat(i.r.a, u8, &.{ scheme, "://", authority });
}
fn repoDepth(s: *spring.Scan, path: []const u8) bool {
    return path.len > s.tree.len and std.mem.count(u8, path[s.tree.len + 1 ..], "/") >= 2;
}
pub fn mcp(s: *spring.Scan) ![]V {
    var m: MCP = .{ .s = s, .rows = .init(s.i.r.a), .identities = .init(s.i.r.a), .seen = .init(s.i.r.a) };
    for ([_][]const u8{ ".claude.json", ".claude/settings.json", ".claude/settings.local.json", "Library/Application Support/Claude/claude_desktop_config.json", ".pi/agent/settings.json", ".pi/agent/mcp.json", ".cursor/mcp.json", ".codex/config.json", ".gemini/config/mcp_config.json", ".gemini/antigravity-cli/settings.json" }) |rel| try m.read(try s.path(rel));
    const claude = try s.path(".claude");
    const entries = spring.vcs.directories(s.i, claude) catch &.{};
    for (entries) |name| if (std.mem.startsWith(u8, name, "settings") and std.mem.endsWith(u8, name, ".json")) {
        try m.read(try s.i.r.path(&.{ claude, name }));
    };
    const toml_path = try s.path(".codex/config.toml");
    const st = std.Io.Dir.cwd().statFile(s.i.r.io, toml_path, .{ .follow_symlinks = false }) catch null;
    if (st) |info| {
        if (info.kind != .file) try s.problem(toml_path, "not a regular file; skipped") else {
            const text = (try s.i.r.read(toml_path)) orelse "";
            var entries_: V = .{ .object = .empty };
            var current: []const u8 = "";
            var lines = std.mem.splitScalar(u8, text, '\n');
            while (lines.next()) |raw| {
                const line = std.mem.trim(u8, raw, " \r\t");
                if (std.mem.startsWith(u8, line, "[")) {
                    current = "";
                    if (std.mem.startsWith(u8, line, "[mcp_servers.") and std.mem.endsWith(u8, line, "]") and !std.mem.endsWith(u8, line, "]]")) {
                        const name = std.mem.trim(u8, line[13 .. line.len - 1], "\"'");
                        if (std.mem.indexOfAny(u8, name, ".[]") == null) {
                            current = name;
                            if (!entries_.object.contains(name)) try entries_.object.put(s.i.r.a, name, .{ .object = .empty });
                        }
                    }
                    continue;
                }
                if (current.len == 0) continue;
                const at = std.mem.indexOfScalar(u8, line, '=') orelse continue;
                const key = std.mem.trim(u8, line[0..at], " \t");
                const value = std.mem.trim(u8, line[at + 1 ..], " \t");
                if (!std.mem.eql(u8, key, "command") and !std.mem.eql(u8, key, "url")) continue;
                if (value.len >= 2 and (value[0] == '"' or value[0] == '\'') and value[value.len - 1] == value[0]) try entries_.object.getPtr(current).?.object.put(s.i.r.a, key, .{ .string = value[1 .. value.len - 1] }) else try s.problem(toml_path, "unsupported TOML command/url value");
            }
            var wrapper: V = .{ .object = .empty };
            try wrapper.object.put(s.i.r.a, "mcp_servers", entries_);
            try m.servers(wrapper, toml_path, "global");
        }
    }
    if (s.tree.len != 0) try walk.ordinary(s, s.tree, &m, MCP.repo);
    return m.rows.items;
}
const Skills = struct {
    s: *spring.Scan,
    rows: std.array_list.Managed(V),
    seen: std.StringHashMap(void),
    fn read(k: *Skills, root: []const u8) !void {
        if (k.seen.contains(root)) return;
        try k.seen.put(root, {});
        const entries = spring.vcs.directories(k.s.i, root) catch |err| {
            if (err != error.FileNotFound) try k.s.problem(root, "cannot read skills directory");
            return;
        };
        for (entries) |name| {
            if (k.s.expired()) break;
            const path = try k.s.i.r.path(&.{ root, name });
            const st = std.Io.Dir.cwd().statFile(k.s.i.r.io, path, .{ .follow_symlinks = false }) catch continue;
            if (st.kind != .directory and st.kind != .sym_link) continue;
            var target: []const u8 = "";
            var broken = false;
            if (st.kind == .sym_link) {
                var buffer: [4096]u8 = undefined;
                const len = std.Io.Dir.cwd().readLink(k.s.i.r.io, path, &buffer) catch 0;
                target = try k.s.i.r.a.dupe(u8, buffer[0..len]);
                _ = std.Io.Dir.cwd().statFile(k.s.i.r.io, path, .{}) catch {
                    broken = true;
                };
            }
            if (!broken) {
                const skill = std.Io.Dir.cwd().statFile(k.s.i.r.io, try k.s.i.r.path(&.{ path, "SKILL.md" }), .{}) catch continue;
                if (skill.kind != .file) continue;
            }
            var row = try spring.maps.value(k.s.i, .{ .name = name, .path = path, .symlink_target = target, .broken_link = broken, .flags = @as([]const []const u8, &.{}) });
            if (broken) try spring.appendFlag(k.s.i, &row, "broken_link");
            try k.rows.append(row);
        }
    }
    fn plugin(k: *Skills, e: spring.Entry) !void {
        if (e.stat.kind == .directory and std.mem.eql(u8, e.name, "skills")) try k.read(e.path);
    }
    fn repo(k: *Skills, e: spring.Entry) !void {
        if (!repoDepth(k.s, e.path) or e.stat.kind != .directory or !std.mem.eql(u8, e.name, "skills")) return;
        const parent = std.fs.path.basename(std.fs.path.dirname(e.path).?);
        if (std.mem.eql(u8, parent, ".claude") or std.mem.eql(u8, parent, ".agents")) try k.read(e.path);
    }
};
pub fn skills(s: *spring.Scan) ![]V {
    var k: Skills = .{ .s = s, .rows = .init(s.i.r.a), .seen = .init(s.i.r.a) };
    for ([_][]const u8{ ".claude/skills", ".agents/skills", ".pi/agent/skills", ".gemini/config/skills" }) |rel| try k.read(try s.path(rel));
    try walk.agents(s, &.{try s.path(".claude/plugins")}, &k, Skills.plugin);
    if (s.tree.len != 0) try walk.ordinary(s, s.tree, &k, Skills.repo);
    for (k.rows.items) |*row| {
        var count: usize = 0;
        const name = string(field(row.*, "name"));
        for (k.rows.items) |other| {
            if (std.mem.eql(u8, string(field(other, "name")), name)) count += 1;
        }
        if (count > 1) {
            try spring.appendFlag(s.i, row, "duplicate_name");
            try spring.maps.put(s.i, row, "duplicates", count);
        }
    }
    return k.rows.items;
}
