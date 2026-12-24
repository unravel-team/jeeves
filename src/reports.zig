// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const Runtime = @import("runtime.zig").Runtime;
const store = @import("report_store.zig");
const replies = @import("operator_replies.zig");
const List = std.array_list.Managed([]const u8);
const trim = std.mem.trim;
const eql = std.mem.eql;

const safe = @import("confined.zig");
const Str = []const u8;
const trimSpace = @import("text.zig").trim;

pub fn validName(folder: Str) bool {
    if (folder.len == 0 or (!std.ascii.isLower(folder[0]) and !std.ascii.isDigit(folder[0]))) return false;
    for (folder) |c| if (!std.ascii.isLower(c) and !std.ascii.isDigit(c) and c != '.' and c != '-') return false;
    return true;
}
pub fn validFolder(r: *Runtime, folder: Str) !void {
    if (!validName(folder)) return r.usage("project folder must use lowercase letters, digits, '.' or '-': {s}", .{try std.json.Stringify.valueAlloc(r.a, folder, .{})});
}
pub fn reportPath(i: Instance, parts: []const []const u8) ![]const u8 {
    var path = i.root;
    for (try std.mem.concat(i.r.a, []const u8, &.{ &.{"projects"}, parts })) |part| {
        path = try i.r.path(&.{ path, part });
        const stat = std.Io.Dir.cwd().statFile(i.r.io, path, .{ .follow_symlinks = false }) catch |err| switch (err) {
            error.FileNotFound => continue,
            else => return i.r.failPath("lstat", path, err),
        };
        if (stat.kind == .sym_link) return i.r.fail("report path must not be a symlink: {s}", .{path});
    }
    return path;
}
fn contains(items: []const []const u8, value: []const u8) bool {
    for (items) |item| if (eql(u8, item, value)) return true;
    return false;
}
pub fn folders(i: Instance, project: []const u8) ![][]const u8 {
    const r = i.r;
    const root = try reportPath(i, &.{});
    const index = (try safe.document(i, "projects/INDEX.md")) orelse "";
    var result = List.init(r.a);
    var rest = index;
    while (std.mem.indexOf(u8, rest, "](")) |at| {
        rest = rest[at + 2 ..];
        const end = std.mem.indexOf(u8, rest, "/progress.md)") orelse continue;
        const name = rest[0..end];
        if (std.mem.indexOfAny(u8, name, "/)") != null or name.len == 0) continue;
        try validFolder(r, name);
        if (!contains(result.items, name)) try result.append(name);
    }
    var dir = safe.directory(r, i.root, "projects") catch |err| switch (err) {
        error.FileNotFound => null,
        else => return r.failPath("open", root, err),
    };
    if (dir) |*d| {
        defer d.close(r.io);
        var names = List.init(r.a);
        var it = d.iterate();
        while (try it.next(r.io)) |entry| if (entry.kind == .directory and !contains(result.items, entry.name)) {
            if (!validName(entry.name)) continue;
            try names.append(try r.a.dupe(u8, entry.name));
        };
        sort(names.items);
        try result.appendSlice(names.items);
    }
    if (project.len > 0) {
        try validFolder(r, project);
        if (!contains(result.items, project)) return r.fail("no project folder named {s}", .{try std.json.Stringify.valueAlloc(r.a, project, .{})});
        return r.a.dupe([]const u8, &.{project});
    }
    return result.items;
}
pub fn sort(items: [][]const u8) void {
    std.mem.sort([]const u8, items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.less);
}
fn findHeading(content: []const u8, heading: []const u8) ?struct { start: usize, end: usize } {
    var pos: usize = 0;
    while (pos <= content.len) {
        const line_end = std.mem.indexOfScalarPos(u8, content, pos, '\n') orelse content.len;
        const line = std.mem.trimEnd(u8, content[pos..line_end], " \t\r");
        if (eql(u8, line, heading)) {
            return .{ .start = pos, .end = if (line_end < content.len) line_end + 1 else content.len };
        }
        if (line_end == content.len) break;
        pos = line_end + 1;
    }
    return null;
}

fn countHeading(content: []const u8, heading: []const u8) usize {
    var count: usize = 0;
    var pos: usize = 0;
    while (pos <= content.len) {
        const line_end = std.mem.indexOfScalarPos(u8, content, pos, '\n') orelse content.len;
        const line = std.mem.trimEnd(u8, content[pos..line_end], " \t\r");
        if (eql(u8, line, heading)) count += 1;
        if (line_end == content.len) break;
        pos = line_end + 1;
    }
    return count;
}

fn isTableSeparator(line: []const u8) bool {
    const trimmed = trim(u8, line, " \t\r");
    if (trimmed.len < 5 or trimmed[0] != '|' or trimmed[trimmed.len - 1] != '|') return false;
    var cols: usize = 0;
    var parts = std.mem.splitScalar(u8, trimmed[1 .. trimmed.len - 1], '|');
    while (parts.next()) |cell| {
        const c = trim(u8, cell, " \t");
        if (c.len < 3) return false;
        var dashes: usize = 0;
        for (c, 0..) |ch, idx| {
            if (ch == '-') dashes += 1 else if (ch == ':' and (idx == 0 or idx + 1 == c.len)) {} else return false;
        }
        if (dashes < 1) return false;
        cols += 1;
    }
    return cols == 3;
}

const Doc = struct { path: Str, revision: Str, text: Str };
pub const Entry = struct { project: Str, kind: Str, section: Str, id: Str, revision: Str, needs_you: bool, text: Str };
const Report = struct { status: Str = "ok", schema: u8 = 1, document: Doc, unread: []Entry, log: []Entry };
const Project = struct { project: Str, title: Str, unread: usize, decisions: usize, needs_you: usize, documents: []const Str };
fn doc(r: *Runtime, path: Str, bytes: Str) !Doc {
    return .{ .path = path, .text = bytes, .revision = try safe.digest(r, bytes) };
}
fn pathFor(i: Instance, folder: Str, kind: Str) !Str {
    try validFolder(i.r, folder);
    if (!eql(u8, kind, "progress") and !eql(u8, kind, "decisions")) return i.r.usage("invalid: expected progress or decisions", .{});
    return std.fmt.allocPrint(i.r.a, "projects/{s}/{s}.md", .{ folder, kind });
}
pub fn readReport(i: Instance, folder: Str, kind: Str) !Str {
    return (try safe.document(i, try pathFor(i, folder, kind))) orelse "";
}
fn entries(r: *Runtime, d: Doc, folder: Str, kind: Str, section: Str, strict: bool) ![]Entry {
    const heading = findHeading(d.text, if (eql(u8, section, "unread")) "## Unread" else "## Log") orelse return &.{};
    var result: std.array_list.Managed(Entry) = .init(r.a);
    var counts = std.StringHashMap(usize).init(r.a);
    var pos = heading.end;
    var start: ?usize = null;
    var end: usize = pos;
    while (true) {
        const stop = std.mem.indexOfScalarPos(u8, d.text, pos, '\n') orelse d.text.len;
        const line = std.mem.trimEnd(u8, d.text[pos..stop], "\r");
        const boundary = pos == d.text.len or std.mem.startsWith(u8, line, "## ");
        const bullet = std.mem.startsWith(u8, line, "- **") or std.mem.startsWith(u8, line, "* **");
        if (boundary or bullet) {
            if (start) |at| {
                const text = d.text[at..end];
                const slot = try counts.getOrPut(text);
                if (!slot.found_existing) slot.value_ptr.* = 0;
                const id = try safe.key(r, &.{ folder, kind, section, text, try std.fmt.allocPrint(r.a, "{d}", .{slot.value_ptr.*}) });
                slot.value_ptr.* += 1;
                try result.append(.{ .project = folder, .kind = kind, .section = section, .id = id, .revision = d.revision, .text = text, .needs_you = std.ascii.findIgnoreCase(text, "needs you") != null });
            }
            if (boundary) {
                if (strict and pos != d.text.len and !(eql(u8, section, "unread") and eql(u8, trimSpace(line), "## Log"))) return r.fail("invalid: unexpected report heading", .{});
                break;
            }
            start = pos;
        } else if (strict and trimSpace(line).len != 0 and (start == null or std.mem.indexOfScalar(u8, " \t>", line[0]) == null or std.mem.startsWith(u8, trimSpace(line), "## "))) return r.fail("invalid: unparsed report fragment", .{});
        if (trimSpace(line).len != 0) end = pos + line.len;
        pos = @min(stop + 1, d.text.len);
    }
    return result.items;
}
fn parse(i: Instance, folder: Str, kind: Str, bytes: Str, strict: bool) !Report {
    const r = i.r;
    if (strict and (countHeading(bytes, "## Unread") != 1 or countHeading(bytes, "## Log") != 1 or findHeading(bytes, "## Unread").?.start >= findHeading(bytes, "## Log").?.start)) return r.fail("invalid: expected one ## Unread followed by one ## Log", .{});
    if (strict) {
        var lines = std.mem.splitScalar(u8, bytes[0..findHeading(bytes, "## Unread").?.start], '\n');
        while (lines.next()) |line| if (std.mem.startsWith(u8, trimSpace(line), "## ") or std.mem.startsWith(u8, line, "- **") or std.mem.startsWith(u8, line, "* **")) return r.fail("invalid: unexpected heading or entry before Unread", .{});
    }
    const d = try doc(r, try pathFor(i, folder, kind), bytes);
    return .{ .document = d, .unread = try entries(r, d, folder, kind, "unread", strict), .log = try entries(r, d, folder, kind, "log", strict) };
}
pub fn report(i: Instance, folder: Str, kind: Str) !Report {
    const held = try store.lock(i);
    defer held.close(i.r.io);
    const bytes = (try safe.document(i, try pathFor(i, folder, kind))) orelse return i.r.fail("unavailable: report not found", .{});
    return parse(i, folder, kind, bytes, false);
}
pub const no_entry = "No unread entry has this ID. A read or changed entry gets a new ID. List the IDs with unread --decisions --json.";
pub const Only = struct { needs_you: bool = false, task: Str = "", entry: Str = "" };
fn shortId(id: Str) Str {
    return id[if (std.mem.lastIndexOfScalar(u8, id, '-')) |at| at + 1 else 0..];
}
// A Bead ID is a whole token. The project prefix can be absent on either side,
// so 3qm.331 matches demo-3qm.331. A longer or shorter ID never matches.
pub fn mentions(text: Str, id: Str) bool {
    if (id.len == 0) return false;
    var tokens: Tokens = .{ .text = text };
    while (tokens.next()) |token| {
        if (eql(u8, token, id) or eql(u8, token, shortId(id)) or eql(u8, shortId(token), id)) return true;
    }
    return false;
}
test mentions {
    const t = std.testing;
    const text = "- **2026-12-24** NEEDS YOU: approve `demo-3qm.331`. See (demo-9zz.4), work--3qm.7 and demo-3qm.33.1.";
    for ([_]Str{ "demo-3qm.331", "3qm.331", "demo-9zz.4", "9zz.4", "3qm.7", "demo-3qm.33.1" }) |id| try t.expect(mentions(text, id));
    for ([_]Str{ "3qm.33", "demo-3qm.33", "demo-3qm", "qm.331", "other-3qm.331", "3qm.3311", "9zz", "" }) |id| try t.expect(!mentions(text, id));
    try t.expect(mentions("closed 3qm.331.", "demo-3qm.331"));
}
// One entry by ID. The caller need not know which file holds it.
pub fn find(i: Instance, project: Str, id: Str) !?Entry {
    const held = try store.lock(i);
    defer held.close(i.r.io);
    for (try folders(i, project)) |folder| for ([_]Str{ "progress", "decisions" }) |kind| {
        for ((try parse(i, folder, kind, try readReport(i, folder, kind), false)).unread) |entry| if (eql(u8, entry.id, id)) return entry;
    };
    return null;
}
pub fn unread(i: Instance, project: Str, with_decisions: bool, only: Only, json: bool) !Str {
    const needs = only.needs_you;
    const decisions = with_decisions or only.entry.len != 0;
    const held = try store.lock(i);
    defer held.close(i.r.io);
    var result = List.init(i.r.a);
    var all: std.array_list.Managed(Entry) = .init(i.r.a);
    for (try folders(i, project)) |folder| {
        for ((&[_]Str{ "progress", "decisions" })[0..if (decisions) 2 else 1]) |kind| {
            var selected = List.init(i.r.a);
            const parsed = try parse(i, folder, kind, try readReport(i, folder, kind), false);
            for (parsed.unread) |entry| if ((!needs or entry.needs_you) and (only.task.len == 0 or mentions(entry.text, only.task)) and (only.entry.len == 0 or eql(u8, entry.id, only.entry))) {
                if (json) {
                    try all.append(entry);
                } else {
                    const body = trimSpace(entry.text);
                    const marker = if (entry.needs_you) std.ascii.findIgnoreCase(body, "needs you") else null;
                    if (marker) |pos| {
                        const end = pos + "needs you".len;
                        try selected.append(try std.fmt.allocPrint(i.r.a, "{s}{f}{s}", .{ body[0..pos], i.r.color.paint(.yellow, body[pos..end]), body[end..] }));
                    } else try selected.append(body);
                }
            };
            if (selected.items.len > 0) try result.append(try std.fmt.allocPrint(i.r.a, "{f} {f} / {s}.md\n\n{s}", .{ i.r.color.paint(.bold, "##"), i.r.color.paint(.cyan, folder), kind, try std.mem.join(i.r.a, "\n\n", selected.items) }));
        }
    }
    if (json) return lineJSON(i.r, .{ .status = "ok", .schema = 1, .entries = all.items });
    if (result.items.len == 0 and only.entry.len != 0) return i.r.a.dupe(u8, no_entry ++ "\n");
    if (result.items.len == 0) return std.fmt.allocPrint(i.r.a, "{f}\n", .{i.r.color.paint(.green, "Nothing unread.")});
    return std.mem.concat(i.r.a, u8, &.{ try std.mem.join(i.r.a, "\n\n", result.items), "\n" });
}
fn lineJSON(r: *Runtime, value: anytype) !Str {
    return std.mem.concat(r.a, u8, &.{ try std.json.Stringify.valueAlloc(r.a, value, .{}), "\n" });
}
pub fn projects(i: Instance, json: bool) !Str {
    const held = try store.lock(i);
    defer held.close(i.r.io);
    const r = i.r;
    var items: std.array_list.Managed(Project) = .init(r.a);
    for (try folders(i, "")) |folder| {
        const progress_file = try safe.document(i, try pathFor(i, folder, "progress"));
        const decision_file = try safe.document(i, try pathFor(i, folder, "decisions"));
        const progress = progress_file orelse "";
        const decisions = (try parse(i, folder, "decisions", decision_file orelse "", false)).unread;
        const documents: []const Str = if (progress_file != null)
            (if (decision_file != null) &.{ "progress", "decisions" } else &.{"progress"})
        else if (decision_file != null) &.{"decisions"} else &.{};
        const unread_ = (try parse(i, folder, "progress", progress, false)).unread;
        var asks: usize = 0;
        for (unread_) |entry| if (entry.needs_you) {
            asks += 1;
        };
        for (decisions) |entry| if (entry.needs_you) {
            asks += 1;
        };
        var title = progress[0 .. std.mem.indexOfScalar(u8, progress, '\n') orelse progress.len];
        if (std.mem.startsWith(u8, title, "#")) title = title[1..];
        title = trimSpace(title);
        if (std.mem.endsWith(u8, title, ": progress")) title = title[0 .. title.len - ": progress".len];
        try items.append(.{ .project = folder, .title = if (title.len == 0) folder else title, .unread = unread_.len, .decisions = decisions.len, .needs_you = asks, .documents = documents });
    }
    if (json) {
        const path = "projects/INDEX.md";
        const index: ?Doc = if (try safe.document(i, path)) |data| try doc(r, path, data) else null;
        return lineJSON(r, .{ .status = "ok", .schema = 1, .index = index, .projects = items.items });
    }
    var rows: std.array_list.Managed([5]Str) = .init(r.a);
    try rows.append(.{ "PROJECT", "UNREAD", "DECISIONS", "NEEDS YOU", "TITLE" });
    for (items.items) |p| try rows.append(.{ p.project, try std.fmt.allocPrint(r.a, "{d}", .{p.unread}), try std.fmt.allocPrint(r.a, "{d}", .{p.decisions}), try std.fmt.allocPrint(r.a, "{d}", .{p.needs_you}), p.title });
    const columns = @import("table.zig").columns;
    var widths = [_]usize{ 0, 0, 0, 0 };
    for (rows.items) |row| for (&widths, 0..) |*w, n| {
        w.* = @max(w.*, columns(row[n]));
    };
    var out: std.Io.Writer.Allocating = .init(r.a);
    for (rows.items, 0..) |row, index| {
        for (row, 0..) |value, n| {
            const style: @import("color.zig").Style = if (index == 0) .bold else if (n == 0) .cyan else if (n == 3 and !std.mem.eql(u8, value, "0")) .yellow else .plain;
            try r.color.write(&out.writer, style, value);
            if (n < widths.len) try out.writer.splatByteAll(' ', widths[n] - columns(value) + 2);
        }
        try out.writer.writeByte('\n');
    }
    return out.written();
}
fn updateCount(r: *Runtime, cell: Str, folder: Str, kind: Str, count: usize) !Str {
    const needle = try std.fmt.allocPrint(r.a, "]({s}/{s}.md)", .{ folder, kind });
    const start = std.mem.indexOf(u8, cell, needle) orelse return r.fail("invalid: missing report link in index", .{});
    const at = start + needle.len;
    if (std.mem.indexOf(u8, cell[at..], needle) != null) return r.fail("invalid: duplicate report link", .{});
    var end = at;
    if (std.mem.startsWith(u8, cell[at..], " (")) {
        end += 2;
        while (end < cell.len and std.ascii.isDigit(cell[end])) end += 1;
        if (end == at + 2 or end == cell.len or cell[end] != ')') return r.fail("invalid: malformed report count", .{});
        end += 1;
    }
    const suffix = if (count == 0) "" else try std.fmt.allocPrint(r.a, " ({d})", .{count});
    return std.mem.concat(r.a, u8, &.{ cell[0..at], suffix, cell[end..] });
}
fn headline(r: *Runtime, raw: Str) !Str {
    const line = trimSpace(raw[0 .. std.mem.indexOfAny(u8, raw, "\r\n") orelse raw.len]);
    if (line.len == 0) return "—";
    var it = (try std.unicode.Utf8View.init(line)).iterator();
    const prefix = it.peek(139);
    const clipped = if (it.peek(140).len < line.len) try std.mem.concat(r.a, u8, &.{ prefix, "…" }) else line;
    return std.mem.replaceOwned(u8, r.a, clipped, "|", "/");
}

fn updateIndex(r: *Runtime, index: Str, folder: Str, counts: [2]usize, latest: ?Str) !Str {
    const needle = try std.fmt.allocPrint(r.a, "]({s}/progress.md)", .{folder});
    var lines = std.mem.splitScalar(u8, index, '\n');
    var table = false;
    var result: ?Str = null;
    while (lines.next()) |line| {
        if (isTableSeparator(line)) {
            table = true;
            continue;
        }
        if (std.mem.indexOf(u8, line, needle) == null) continue;
        if (!table or result != null) return r.fail("invalid: ambiguous project row in index", .{});
        const row = trim(u8, line, " \r\t");
        if (row.len < 2 or row[0] != '|' or row[row.len - 1] != '|' or std.mem.countScalar(u8, row, '|') != 4) return r.fail("invalid: expected three index columns", .{});
        var cells = std.mem.splitScalar(u8, row[1 .. row.len - 1], '|');
        _ = cells.next();
        const cell = cells.next().?;
        var updated = cell;
        for ([_]Str{ "progress", "decisions" }, counts) |kind, count| updated = try updateCount(r, updated, folder, kind, count);
        const at = @intFromPtr(cell.ptr) - @intFromPtr(index.ptr);
        const news = cells.next().?;
        const old = news[0 .. std.mem.indexOf(u8, news, "; ") orelse news.len];
        const title = try headline(r, if (counts[0] + counts[1] == 0) "" else latest orelse old);
        result = try std.mem.concat(r.a, u8, &.{ index[0..at], updated, "| ", title, " ", index[at + cell.len + 1 + news.len ..] });
    }
    return result orelse return r.fail("invalid: missing project row in index", .{});
}
// An ambiguous suffix must never make a mixed entry eligible.
const Ledger = std.StringHashMap(bool);
fn ledger(i: Instance) !Ledger {
    var ids = Ledger.init(i.r.a);
    const issues = try @import("tasks.zig").br(i, &.{ "list", "--status", "all", "--limit", "0", "--no-auto-import", "--no-auto-flush" });
    for (issues) |issue| {
        if (issue.id.len == 0) return i.r.fail("invalid Beads id", .{});
        const closed = eql(u8, issue.status, "closed");
        const full = try ids.getOrPut(issue.id);
        full.value_ptr.* = !full.found_existing and closed;
        if (std.mem.lastIndexOfScalar(u8, issue.id, '-')) |at| {
            const alias = try ids.getOrPut(issue.id[at + 1 ..]);
            alias.value_ptr.* = !alias.found_existing and closed;
        }
    }
    return ids;
}
fn hasOperatorReply(operator: Str, text: Str) bool {
    const who = trimSpace(operator);
    if (who.len == 0) return false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = trimSpace(raw);
        if (!std.mem.startsWith(u8, line, ">")) continue;
        const rest = trimSpace(line[1..]);
        if (std.ascii.startsWithIgnoreCase(rest, who) and
            (rest.len == who.len or rest[who.len] == ':' or std.mem.startsWith(u8, rest[who.len..], " (")))
            return true;
    }
    return false;
}
// Words that can be a Bead ID: letters, digits and single '-', '.' or '_' inside.
const Tokens = struct {
    text: Str,
    at: usize = 0,
    fn next(t: *Tokens) ?Str {
        const text = t.text;
        var start = t.at;
        while (t.at <= text.len) {
            const n = t.at;
            t.at += 1;
            const double_dash = n < text.len and text[n] == '-' and n > start and text[n - 1] == '-';
            if (!double_dash and n < text.len and (std.ascii.isAlphanumeric(text[n]) or std.mem.indexOfScalar(u8, "-._", text[n]) != null)) continue;
            const token = trim(u8, text[start..n], ".-_");
            start = n + 1;
            if (token.len != 0) return token;
        }
        return null;
    }
};
fn allClosed(ids: Ledger, text: Str) bool {
    var found = false;
    var tokens: Tokens = .{ .text = text };
    while (tokens.next()) |token| {
        if (ids.get(token)) |closed| {
            if (!closed) return false;
            found = true;
        }
    }
    return found;
}

pub fn archive(i: Instance, o: @import("cli.zig").Options) !Str {
    const r = i.r;
    const held = if (o.dry_run) null else try store.lock(i);
    defer if (held) |file| file.close(r.io);
    const ids = if (o.closed) try ledger(i) else null;
    const pending_replies = if (o.closed) try replies.pendingEntryIds(i) else null;
    const path = "projects/INDEX.md";
    var index = (try safe.document(i, path)) orelse return r.fail("invalid: missing report index", .{});
    var totals = [_]usize{ 0, 0 };
    for (try folders(i, o.project)) |folder| {
        var writes: std.array_list.Managed(store.Write) = .init(r.a);
        var counts = [_]usize{ 0, 0 };
        var latest: ?Str = null;
        var present = false;
        for ([_]Str{ "progress", "decisions" }, 0..) |kind, n| {
            const bytes = (try safe.document(i, try pathFor(i, folder, kind))) orelse continue;
            present = true;
            const view = try parse(i, folder, kind, bytes, true);
            var keep = List.init(r.a);
            var move = List.init(r.a);
            for (view.unread) |entry| {
                const eligible = if (ids) |map|
                    !entry.needs_you and !pending_replies.?.contains(entry.id) and !hasOperatorReply(i.config.operator.name, entry.text) and allClosed(map, entry.text)
                else
                    true;
                if ((o.all or o.decisions == (n == 1)) and eligible) {
                    try move.append(entry.text);
                } else {
                    if (latest == null) latest = stripDate(entry.text);
                    try keep.append(entry.text);
                }
            }
            counts[n] = keep.items.len;
            if (move.items.len == 0) continue;
            totals[n] += move.items.len;
            const unread_h = findHeading(bytes, "## Unread").?;
            const log = findHeading(bytes, "## Log").?;
            const eol: Str = if (std.mem.indexOf(u8, bytes, "\r\n") != null) "\r\n" else "\n";
            const gap = try std.mem.concat(r.a, u8, &.{ eol, eol });
            const edited = try std.mem.concat(r.a, u8, &.{ bytes[0..unread_h.end], eol, try std.mem.join(r.a, gap, keep.items), if (keep.items.len == 0) "" else gap, bytes[log.start..log.end], if (bytes[log.end - 1] == '\n') "" else eol, eol, try std.mem.join(r.a, gap, move.items), eol, bytes[log.end..] });
            const next = try parse(i, folder, kind, edited, true);
            if (next.unread.len != keep.items.len or next.log.len != view.log.len + move.items.len) return r.fail("invalid: cannot archive report safely", .{});
            try writes.append(.{ .path = view.document.path, .old = view.document.revision, .bytes = edited });
        }
        if (!present) continue;
        const needle = try std.fmt.allocPrint(r.a, "]({s}/progress.md)", .{folder});
        const in_index = std.mem.indexOf(u8, index, needle) != null;
        if (writes.items.len == 0 and (o.closed or !in_index)) continue;
        if (in_index or counts[0] + counts[1] > 0) {
            const updated = try updateIndex(r, index, folder, counts, if (writes.items.len > 0) latest else null);
            if (!eql(u8, updated, index)) {
                try writes.append(.{ .path = path, .old = try safe.digest(r, index), .bytes = updated });
                index = updated;
            }
        }
        if (!o.dry_run and writes.items.len > 0) try store.commit(i, writes.items);
    }
    const total = totals[0] + totals[1];
    if (o.json) return lineJSON(r, .{ .status = "ok", .schema = 1, .dry_run = o.dry_run, .archived = total, .progress = totals[0], .decisions = totals[1] });
    return std.fmt.allocPrint(r.a, "{s} {d} {s} ({d} progress, {d} decisions).\n", .{ if (o.dry_run) "Would archive" else "Archived", total, if (total == 1) "entry" else "entries", totals[0], totals[1] });
}
const Selection = struct { entry: Entry, n: usize };
fn locate(r: *Runtime, view: Report, id: Str) !Selection {
    var selected: ?Selection = null;
    for ([_][]Entry{ view.unread, view.log }) |section| for (section, 0..) |entry, n| {
        if (!eql(u8, entry.id, id)) continue;
        if (selected != null) return r.fail("invalid: ambiguous entry", .{});
        selected = .{ .entry = entry, .n = n };
    };
    return selected orelse return r.fail("stale: entry changed or moved", .{});
}
pub fn change(i: Instance, o: @import("cli.zig").Options, body: ?Str) !Str {
    const r = i.r;
    // The manager follows a reply receipt as an operator instruction. A worker must not record one.
    if (body != null) for (@import("worker_intercom.zig").keys) |key| {
        if (r.env.get(key)) |value| if (value.len != 0) return r.fail("report replies require an operator or manager session, not a worker", .{});
    };
    const held = try store.lock(i);
    defer held.close(r.io);
    const path = try pathFor(i, o.project, o.kind);
    _ = try reportPath(i, &.{ o.project, std.fs.path.basename(path) });
    const bytes = (try safe.document(i, path)) orelse return r.fail("stale: report no longer exists", .{});
    if (!eql(u8, try safe.digest(r, bytes), o.revision)) return r.fail("stale: reload the report before editing", .{});
    const view = try parse(i, o.project, o.kind, bytes, true);
    const selected = try locate(r, view, o.id);
    const entry = selected.entry;
    const unread_entry = eql(u8, entry.section, "unread");
    if (body == null and !unread_entry) return r.fail("invalid: only unread entries can move", .{});
    const start = @intFromPtr(entry.text.ptr) - @intFromPtr(bytes.ptr);
    const end = start + entry.text.len;
    const eol: Str = if (std.mem.indexOf(u8, bytes, "\r\n") != null) "\r\n" else "\n";
    const quoted = if (body) |text| try replies.quote(i, text) else null;
    // A reply to an unread entry also marks it read: the entry and its reply move to Log together.
    const moved = if (quoted) |quote| try std.mem.concat(r.a, u8, &.{ entry.text, eol, quote }) else entry.text;
    const edited = if (!unread_entry) try std.mem.concat(r.a, u8, &.{ bytes[0..end], eol, quoted.?, bytes[end..] }) else blk: {
        const log = findHeading(bytes, "## Log").?.end;
        var after = (std.mem.indexOfScalarPos(u8, bytes, end, '\n') orelse return error.InvalidEntry) + 1;
        // Take the blank lines after the entry too, so Unread keeps one gap between entries.
        while (std.mem.indexOfScalarPos(u8, bytes[0..log], after, '\n')) |stop| {
            if (trimSpace(bytes[after..stop]).len != 0) break;
            after = stop + 1;
        }
        break :blk try std.mem.concat(r.a, u8, &.{ bytes[0..start], bytes[after..log], if (bytes[log - 1] == '\n') "" else eol, eol, moved, eol, bytes[log..] });
    };
    const next = try parse(i, o.project, o.kind, edited, true);
    const index = (try safe.document(i, "projects/INDEX.md")) orelse return r.fail("invalid: missing report index", .{});
    const progress = eql(u8, o.kind, "progress");
    const other: Str = if (progress) "decisions" else "progress";
    const other_entries = (try parse(i, o.project, other, try readReport(i, o.project, other), true)).unread;
    const other_count = other_entries.len;
    const remaining = next.unread.len;
    const report_write: store.Write = .{ .path = path, .old = o.revision, .bytes = edited };
    const revision = next.document.revision;
    var writes: std.array_list.Managed(store.Write) = .init(r.a);
    try writes.append(report_write);
    if (unread_entry) {
        if (next.log.len != view.log.len + 1 or remaining + 1 != view.unread.len or !eql(u8, next.log[0].text, moved)) return r.fail("invalid: cannot move this entry safely", .{});
        const updated = try updateIndex(r, index, o.project, if (progress) .{ remaining, other_count } else .{ other_count, remaining }, if (remaining > 0) stripDate(next.unread[0].text) else if (other_count > 0) stripDate(other_entries[0].text) else null);
        try writes.append(.{ .path = "projects/INDEX.md", .old = try safe.digest(r, index), .bytes = updated });
    } else if (next.log.len <= selected.n or next.log.len != view.log.len or remaining != view.unread.len) return r.fail("invalid: cannot reply to this entry safely", .{});
    const entry_id = next.log[if (unread_entry) 0 else selected.n].id;
    if (quoted) |quote| {
        const id = try safe.key(r, &.{ o.project, o.kind, o.revision, o.id });
        const rec: replies.Receipt = .{ .id = id, .path = path, .entry_id = entry_id, .revision = revision, .old_entry_id = o.id, .old_revision = o.revision, .at = try @import("util").rfc3339.formatTime(r, @intFromFloat(r.now())), .text = quote };
        try store.create(i, i.base_state, "", store.mailbox);
        try writes.append(.{ .path = try std.fmt.allocPrint(r.a, "{s}/{s}.json", .{ store.mailbox, id }), .old = null, .bytes = try std.json.Stringify.valueAlloc(r.a, rec, .{}) });
    }
    try store.commit(i, writes.items);
    if (quoted == null) return lineJSON(r, .{ .status = "ok", .schema = 1, .result = "moved", .project = o.project, .kind = o.kind, .entry_id = entry_id, .revision = revision, .remaining = remaining });
    return lineJSON(r, .{ .status = "ok", .schema = 1, .result = "saved", .project = o.project, .kind = o.kind, .entry_id = entry_id, .revision = revision, .notification = "pending", .marked_read = unread_entry, .remaining = remaining });
}
pub const NoteOptions = struct { decision: bool = false, whats_new: []const u8 = "", title: []const u8 = "" };
// The report contract uses the local calendar date, not a UTC day boundary.
const TM = extern struct { sec: c_int, min: c_int, hour: c_int, mday: c_int, mon: c_int, year: c_int, wday: c_int, yday: c_int, isdst: c_int, gmtoff: c_long, zone: ?[*:0]const u8 };
extern "c" fn localtime_r(*const i64, *TM) ?*TM;
fn date(r: *Runtime) ![]const u8 {
    const seconds: i64 = @intFromFloat(r.now());
    var tm: TM = undefined;
    if (localtime_r(&seconds, &tm) == null) return error.InvalidTime;
    return std.fmt.allocPrint(r.a, "{d:0>4}-{d:0>2}-{d:0>2}", .{ @as(u32, @intCast(tm.year + 1900)), @as(u32, @intCast(tm.mon + 1)), @as(u32, @intCast(tm.mday)) });
}
fn stripDate(text: []const u8) []const u8 {
    if (text.len < 2 or (text[0] != '-' and text[0] != '*') or std.mem.indexOfScalar(u8, " \t\r\n\x0c", text[1]) == null) return text;
    const rest = std.mem.trimStart(u8, text[1..], " \t\r\n\x0c");
    if (rest.len < 14 or !std.mem.startsWith(u8, rest, "**") or !eql(u8, rest[12..14], "**")) return text;
    for (rest[2..12], 0..) |c, n| {
        if (n == 4 or n == 7) {
            if (c != '-') return text;
        } else if (!std.ascii.isDigit(c)) return text;
    }
    return rest[14..];
}
pub const Noted = struct { status: Str = "ok", schema: u8 = 1, result: Str = "added", project: Str, kind: Str, path: Str, entry_id: Str, revision: Str };
pub fn note(i: Instance, folder: []const u8, text: []const u8, opts: NoteOptions) !Noted {
    const r = i.r;
    try validFolder(r, folder);
    const body = trimSpace(stripDate(trimSpace(text)));
    if (body.len == 0) return r.usage("entry text is empty", .{});
    for ([_][]const u8{ opts.title, opts.whats_new }) |s| if (std.mem.indexOfAny(u8, s, "\n\r|") != null) return r.usage("title and whats-new must be single-line table text without '|'", .{});
    const held = try store.lock(i);
    defer held.close(r.io);
    const index = (try safe.document(i, "projects/INDEX.md")) orelse return r.fail("read report index: file does not exist", .{});
    var lines = List.init(r.a);
    var split = std.mem.splitScalar(u8, if (std.mem.endsWith(u8, index, "\n")) index[0 .. index.len - 1] else index, '\n');
    var table: ?usize = null;
    while (split.next()) |line| {
        if (isTableSeparator(line) and table == null) table = lines.items.len;
        try lines.append(line);
    }
    if (table == null) return r.fail("report index has no 3-column Markdown table separator", .{});
    const dir = try reportPath(i, &.{folder});
    const stat = std.Io.Dir.cwd().statFile(r.io, dir, .{}) catch |err| switch (err) {
        error.FileNotFound => null,
        else => return r.failPath("stat", dir, err),
    };
    const create = stat == null;
    if (create and trimSpace(opts.title).len == 0) return r.fail("no project folder {s}; pass --title to create it", .{try std.json.Stringify.valueAlloc(r.a, folder, .{})});
    var reports: [2][]const u8 = undefined;
    const kinds = [_][]const u8{ "progress", "decisions" };
    for (kinds, 0..) |kind, n| {
        const content = if (create) try std.fmt.allocPrint(r.a, "# {s}: {s}\n\n## Unread\n\n## Log\n", .{ opts.title, kind }) else try readReport(i, folder, kind);
        const unread_h = findHeading(content, "## Unread");
        const log_h = findHeading(content, "## Log");
        if (countHeading(content, "## Unread") != 1 or countHeading(content, "## Log") != 1 or unread_h == null or log_h == null or unread_h.?.start > log_h.?.start) return r.fail("{s}/{s}.md requires '## Unread' and '## Log' headings", .{ folder, kind });
        reports[n] = content;
    }
    const original = reports;
    const selected: usize = if (opts.decision) 1 else 0;
    var entry: std.Io.Writer.Allocating = .init(r.a);
    var body_lines = std.mem.splitScalar(u8, body, '\n');
    try entry.writer.print("- **{s}** {s}", .{ try date(r), body_lines.next().? });
    while (body_lines.next()) |line| try entry.writer.print("\n  {s}", .{trimSpace(line)});
    const at = findHeading(reports[selected], "## Unread").?.end;
    reports[selected] = try std.fmt.allocPrint(r.a, "{s}\n{s}\n\n{s}", .{ reports[selected][0..at], entry.written(), std.mem.trimStart(u8, reports[selected][at..], "\n") });
    var cells: [3][]const u8 = .{ if (opts.title.len == 0) folder else opts.title, "", "" };
    const needle = try std.fmt.allocPrint(r.a, "]({s}/progress.md)", .{folder});
    for (lines.items, 0..) |line, n| if (std.mem.indexOf(u8, line, needle) != null) {
        var old = std.mem.splitScalar(u8, trim(u8, line, "|"), '|');
        for (&cells) |*cell| cell.* = trimSpace(old.next() orelse return r.fail("malformed index row for {s}", .{folder}));
        if (old.next() != null) return r.fail("malformed index row for {s}", .{folder});
        _ = lines.orderedRemove(n);
        if (n < table.?) table.? -= 1;
        break;
    };
    var links = List.init(r.a);
    var noted: Entry = undefined;
    for (kinds, reports) |kind, content| {
        var link = try std.fmt.allocPrint(r.a, "[{s}]({s}/{s}.md)", .{ kind, folder, kind });
        const view = try parse(i, folder, kind, content, true);
        const count = view.unread.len;
        if (eql(u8, kind, kinds[selected])) noted = view.unread[0];
        if (count > 0) link = try std.fmt.allocPrint(r.a, "{s} ({d})", .{ link, count });
        try links.append(link);
    }
    var extra = std.mem.splitSequence(u8, cells[1], ", ");
    while (extra.next()) |link| if (link.len > 0 and !std.mem.startsWith(u8, link, "[progress]") and !std.mem.startsWith(u8, link, "[decisions]")) {
        try links.append(link);
    };
    cells[1] = try std.mem.join(r.a, ", ", links.items);
    cells[2] = try headline(r, if (opts.whats_new.len > 0) opts.whats_new else body);
    try lines.insert(table.? + 1, try std.fmt.allocPrint(r.a, "| {s} |", .{try std.mem.join(r.a, " | ", &cells)}));
    if (create) try store.create(i, i.root, "projects", folder);
    var writes: std.array_list.Managed(store.Write) = .init(r.a);
    for (kinds, reports, 0..) |kind, content, n| if (create or n == selected) {
        try writes.append(.{ .path = try pathFor(i, folder, kind), .old = if (create) null else try safe.digest(r, original[n]), .bytes = content });
    };
    try writes.append(.{ .path = "projects/INDEX.md", .old = try safe.digest(r, index), .bytes = try std.mem.concat(r.a, u8, &.{ try std.mem.join(r.a, "\n", lines.items), "\n" }) });
    try store.commit(i, writes.items);
    @import("projects_watch.zig").recordSelfWrite(i);
    return .{ .project = folder, .kind = kinds[selected], .path = try pathFor(i, folder, kinds[selected]), .entry_id = noted.id, .revision = noted.revision };
}
