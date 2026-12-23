// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const safe = @import("confined.zig");
const Runtime = @import("runtime.zig").Runtime;
const Str = []const u8;
const eq = std.mem.eql;

pub const plugin = "rex.plugin{name='org.jeeves.cockpit', module='jeeves_cockpit'}";
const State = enum { current, missing, not_configured, conflict };
pub const Checks = struct {
    directory: Str,
    actions: State,
    plugin: State,
    wrapper: State,

    pub fn wired(c: Checks) bool {
        return c.actions == .current and c.plugin == .current and c.wrapper == .current;
    }
};

pub const Include = struct {
    absolute: Str,
    suffix: ?Str,
    line: Str,
};

pub fn wire(r: *Runtime, checks: Checks, actions: Include, wrapper: Include) !void {
    if (checks.wired()) return;
    if (checks.actions == .conflict or checks.wrapper == .conflict)
        return r.fail("Cannot safely read Rex configuration in {s}. Check permissions and links.", .{checks.directory});
    _ = try std.Io.Dir.cwd().createDirPathStatus(r.io, checks.directory, .fromMode(0o700));
    if (checks.wrapper != .current) try append(r, checks.directory, "jeeves_cockpit.lua", checks.wrapper, wrapper.line);
    if (checks.actions != .current or checks.plugin != .current) {
        const lines = if (checks.actions == .current) plugin else if (checks.plugin == .current) actions.line else try std.mem.join(r.a, "\n", &.{ actions.line, plugin });
        try append(r, checks.directory, "init.lua", checks.actions, lines);
    }
}

fn append(r: *Runtime, dir: Str, name: Str, state: State, lines: Str) !void {
    const path = try r.path(&.{ dir, name });
    const cwd = std.Io.Dir.cwd();
    const f = (if (state == .missing)
        cwd.createFile(r.io, path, .{ .exclusive = true, .permissions = .fromMode(0o600) })
    else
        cwd.openFile(r.io, path, .{ .mode = .write_only, .follow_symlinks = false })) catch |err| return r.failPath("append", path, err);
    defer f.close(r.io);
    const stat = try f.stat(r.io);
    if (stat.kind != .file) return error.UnsafePath;
    const bytes = try std.mem.concat(r.a, u8, &.{ if (stat.size == 0) "" else "\n", lines, "\n" });
    try @import("util").files.appendBytes(r.io, f, bytes);
}

pub fn inspect(r: *Runtime, actions: Include, wrapper: Include) !Checks {
    const xdg = r.env.get("XDG_CONFIG_HOME") orelse "";
    const dir = if (xdg.len != 0) try r.path(&.{ xdg, "rex" }) else try r.path(&.{ r.env.get("HOME") orelse return r.fail("Rex configuration requires HOME or XDG_CONFIG_HOME", .{}), ".config", "rex" });
    const init = read(r, dir, "init.lua");
    return .{
        .directory = dir,
        .actions = init.check(.{ .dofile = actions }),
        .plugin = init.check(.plugin),
        .wrapper = read(r, dir, "jeeves_cockpit.lua").check(.{ .dofile = wrapper }),
    };
}

const Call = union(enum) { dofile: Include, plugin };

const File = union(enum) {
    absent: State,
    lua: Str,

    fn check(file: File, expected: Call) State {
        switch (file) {
            .absent => |state| return state,
            .lua => |source| {
                var tokens = Tokens{ .rest = source };
                var previous: Str = "";
                while (tokens.next()) |token| {
                    if (!eq(u8, previous, ".") and !eq(u8, previous, ":")) {
                        var call = tokens;
                        const matches = switch (expected) {
                            .dofile => |include| eq(u8, token, "dofile") and call.take("(") and call.path(include) and call.take(")"),
                            .plugin => eq(u8, token, "rex") and call.pluginCall(),
                        };
                        if (matches) return .current;
                    }
                    previous = token;
                }
                return .not_configured;
            },
        }
    }
};

fn read(r: *Runtime, dir: Str, name: Str) File {
    const data = load(r, dir, name) catch |err| return .{ .absent = if (err == error.FileNotFound) .missing else .conflict };
    return .{ .lua = data };
}

// Dotfiles managers link the Rex directory and the files in it. Inspection
// follows links, but appending to a linked file needs manual review. It still requires a regular file within the limit.
fn load(r: *Runtime, dir: Str, name: Str) !Str {
    var d = try std.Io.Dir.cwd().openDir(r.io, dir, .{});
    defer d.close(r.io);
    // Check the kind before opening. Opening a pipe can wait forever.
    const stat = try d.statFile(r.io, name, .{ .follow_symlinks = true });
    if (stat.kind != .file) return error.UnsafePath;
    const f = try d.openFile(r.io, name, .{ .allow_directory = false });
    defer f.close(r.io);
    const actual = try f.stat(r.io);
    if (actual.kind != .file or actual.inode != stat.inode) return error.UnsafePath;
    var buf: [4096]u8 = undefined;
    var reader = f.reader(r.io, &buf);
    return reader.interface.allocRemaining(r.a, .limited(safe.limit));
}

// Inspect literal calls without executing user code. Keep strings opaque so
// examples inside a comment or string cannot satisfy a wiring check.
const Tokens = struct {
    rest: Str,

    fn longString(s: Str) ?usize {
        if (s.len == 0 or s[0] != '[') return null;
        var end: usize = 1;
        while (end < s.len and s[end] == '=') end += 1;
        if (end == s.len or s[end] != '[') return null;
        var i = end + 1;
        while (i + end < s.len) : (i += 1) {
            if (s[i] == ']' and s[i + end] == ']' and eq(u8, s[i + 1 .. i + end], s[1..end])) return i + end + 1;
        }
        return s.len;
    }

    fn next(t: *Tokens) ?Str {
        while (true) {
            const s = std.mem.trimStart(u8, t.rest, &std.ascii.whitespace);
            if (s.len == 0) return null;
            if (std.mem.startsWith(u8, s, "--")) {
                const n = longString(s[2..]) orelse std.mem.indexOfAny(u8, s[2..], "\r\n") orelse return null;
                t.rest = s[2 + n ..];
                continue;
            }
            var n: usize = 1;
            if (s[0] == '\'' or s[0] == '"') {
                while (n < s.len) {
                    const c = s[n];
                    n += 1;
                    if (c == s[0]) break;
                    if (c == '\\' and n < s.len) n += 1;
                }
            } else if (longString(s)) |len| {
                n = len;
            } else if (std.ascii.isAlphanumeric(s[0]) or s[0] == '_') {
                while (n < s.len and (std.ascii.isAlphanumeric(s[n]) or s[n] == '_')) n += 1;
            }
            t.rest = s[n..];
            return s[0..n];
        }
    }

    fn take(t: *Tokens, expected: Str) bool {
        var copy = t.*;
        if (!eq(u8, copy.next() orelse return false, expected)) return false;
        t.* = copy;
        return true;
    }

    fn literal(t: *Tokens, value: Str) bool {
        const s = t.next() orelse return false;
        return s.len == value.len + 2 and (s[0] == '\'' or s[0] == '"') and eq(u8, value, s[1 .. s.len - 1]);
    }

    fn path(t: *Tokens, include: Include) bool {
        if (!t.take("os")) return t.literal(include.absolute);
        const suffix = include.suffix orelse return false;
        return t.take(".") and t.take("getenv") and t.take("(") and t.literal("HOME") and
            t.take(")") and t.take(".") and t.take(".") and t.literal(suffix);
    }

    fn pluginCall(t: *Tokens) bool {
        if (!t.take(".") or !t.take("plugin")) return false;
        const parens = t.take("(");
        if (!t.take("{")) return false;
        var name = false;
        var module = false;
        while (!t.take("}")) {
            if (t.take("name")) {
                name = t.take("=") and t.literal("org.jeeves.cockpit");
            } else if (t.take("module")) {
                module = t.take("=") and t.literal("jeeves_cockpit");
            } else return false;
            if (!t.take(",") and !t.take(";")) {
                if (!t.take("}")) return false;
                break;
            }
        }
        return name and module and (!parens or t.take(")"));
    }
};
