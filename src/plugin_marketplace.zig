// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const m = @import("plugin_manifest.zig");
const R = @import("runtime.zig").Runtime;
const store = @import("plugin_store.zig");
const archive = @import("plugin_archive.zig");
const sources = @import("plugin_source.zig");
const Dir = std.Io.Dir;
pub const Catalog = struct { name: []const u8, origin: []const u8, revision: []const u8, tracking_ref: ?[]const u8 = null, plugins: []const Entry };
pub const Entry = struct { name: []const u8, repo: ?[]const u8 = null, subdir: []const u8 = "", defaults: m.Defaults };
pub const Selection = struct { catalog: Catalog, entry: Entry };
pub fn parse(r: *R, bytes: []const u8, origin: []const u8, revision: []const u8) !Catalog {
    if (bytes.len > m.limit) return error.CatalogTooLarge;
    const v = try r.json(m.V, bytes);
    if (!m.fields(v, &.{ "name", "owner", "plugins" }, &.{ "description", "version", "metadata", "$schema" })) return error.UnsupportedMarketplaceField;
    if (v.object.get("name").? != .string or !m.name(m.str(v, "name"), true) or v.object.get("owner").? != .object or v.object.get("plugins").? != .array) return error.InvalidMarketplace;
    if (v.object.get("metadata")) |meta| {
        if (!m.fields(meta, &.{}, &.{ "description", "version" })) return error.UnsupportedMarketplaceMetadata;
    }
    const owner = v.object.get("owner").?;
    if (!m.fields(owner, &.{"name"}, &.{ "email", "url" }) or owner.object.get("name").? != .string) return error.InvalidMarketplaceOwner;
    var entries: std.ArrayList(Entry) = .empty;
    for (m.list(v, "plugins")) |p| {
        if (!m.fields(p, &.{ "name", "source" }, &.{ "description", "version", "author", "homepage", "repository", "license", "keywords", "category", "tags", "strict" })) return error.UnsupportedCatalogEntryField;
        if (p.object.get("name").? != .string or !m.name(m.str(p, "name"), true)) return error.InvalidCatalogEntry;
        var entry = Entry{ .name = m.str(p, "name"), .defaults = .{ .name = m.str(p, "name") } };
        if (p.object.get("description")) |v_| {
            if (v_ != .string) return error.InvalidCatalogEntry;
            entry.defaults.description = v_.string;
        }
        if (p.object.get("version")) |v_| {
            if (v_ != .string or !m.version(v_.string)) return error.InvalidCatalogEntry;
            entry.defaults.version = v_.string;
        }
        if (p.object.get("strict")) |v_| {
            if (v_ != .bool) return error.InvalidCatalogEntry;
            entry.defaults.optional_manifest = !v_.bool;
        }
        for (entries.items) |e| if (m.eq(e.name, entry.name)) return error.DuplicateCatalogEntry;
        const src = p.object.get("source").?;
        if (src == .string and (m.eq(src.string, ".") or std.mem.startsWith(u8, src.string, "./"))) {
            entry.subdir = if (src.string.len == 1) "" else src.string[2..];
            if (entry.subdir.len != 0 and !m.path(entry.subdir)) return error.InvalidCatalogPath;
        } else {
            const locator = if (src == .string) src.string else blk: {
                if (src != .object or (src.object.get("source") orelse return error.InvalidCatalogSource) != .string) return error.InvalidCatalogSource;
                const kind = m.str(src, "source");
                const field: []const u8 = if (m.eq(kind, "github")) "repo" else if (m.eq(kind, "url")) "url" else return error.UnsupportedCatalogSource;
                if (!m.fields(src, &.{ "source", field }, &.{}) or src.object.get(field).? != .string) return error.UnsupportedCatalogSource;
                break :blk m.str(src, field);
            };
            entry.repo = sources.repository(locator) orelse return error.InvalidCatalogSource;
        }
        try entries.append(r.a, entry);
    }
    return .{ .name = m.str(v, "name"), .origin = origin, .revision = revision, .plugins = entries.items };
}
fn key(r: *R, name: []const u8) ![]const u8 {
    if (!m.name(name, true)) return error.InvalidMarketplaceName;
    return std.mem.concat(r.a, u8, &.{ name, ".json" });
}
fn get(s: store.Store, dir: Dir, name: []const u8) !Catalog {
    const file = try key(s.r, name);
    const bytes = try dir.readFileAlloc(s.r.io, file, s.r.a, .limited(2 * m.limit));
    const cat = try s.r.json(Catalog, bytes);
    if (!m.eq(cat.name, name)) return error.InvalidMarketplaceName;
    return cat;
}
pub fn resolve(r: *R, home: ?[]const u8, id: []const u8, name: []const u8) !Selection {
    var s = try store.Store.open(r, home, false);
    defer s.close();
    var d = store.sub(r, s.dir, ".marketplaces", false) catch return r.fail("restore marketplace {s} to install or update", .{name});
    defer d.close(r.io);
    const cat = get(s, d, name) catch return r.fail("restore marketplace {s} to install or update", .{name});
    for (cat.plugins) |entry| if (m.eq(entry.name, id)) return .{ .catalog = cat, .entry = entry };
    return error.MarketplaceEntryNotFound;
}
pub fn hint(r: *R, bytes: []const u8, source: []const u8) !void {
    const cat = try parse(r, bytes, source, "");
    var msg: std.Io.Writer.Allocating = .init(r.a);
    try msg.writer.print("marketplace {s}: jeeves plugin marketplace add {s}", .{ cat.name, source });
    for (cat.plugins) |p| try msg.writer.print("; jeeves plugin install {s}@{s}", .{ p.name, cat.name });
    return r.fail("{s}", .{msg.written()});
}
pub fn run(r: *R, home: ?[]const u8, a: []const []const u8, out: *std.Io.Writer, machine: bool) !void {
    if (a.len == 0) return r.usage("expected marketplace add|list|update|remove", .{});
    const list = m.eq(a[0], "list");
    const add = m.eq(a[0], "add");
    const remove = m.eq(a[0], "remove");
    if ((!list and !add and !remove and !m.eq(a[0], "update")) or a.len != @as(usize, if (list) 1 else 2)) return r.usage("expected marketplace add SOURCE, list, update MARKET or remove MARKET", .{});
    var s = store.Store.open(r, home, add) catch |err| {
        if (list and err == error.FileNotFound) return out.writeAll("[]\n");
        return err;
    };
    defer s.close();
    var dir = store.sub(r, s.dir, ".marketplaces", add) catch |err| {
        if (list and err == error.FileNotFound) return out.writeAll("[]\n");
        return err;
    };
    defer dir.close(r.io);
    if (list) {
        var rows: std.ArrayList(Catalog) = .empty;
        var it = dir.iterate();
        while (try it.next(r.io)) |item| {
            if (!std.mem.endsWith(u8, item.name, ".json")) continue;
            try rows.append(r.a, try get(s, dir, item.name[0 .. item.name.len - 5]));
        }
        if (machine) return out.print("{f}\n", .{std.json.fmt(rows.items, .{})});
        for (rows.items) |cat| {
            try out.print("{s} {f} {s}\n", .{ cat.name, std.json.fmt(cat.origin, .{}), cat.revision });
            for (cat.plugins) |entry| try out.print("  {s}@{s}\n", .{ entry.name, cat.name });
        }
        return;
    }
    if (remove) {
        _ = try get(s, dir, a[1]);
        try dir.deleteFile(r.io, try key(r, a[1]));
        if (machine) return out.print("{f}\n", .{std.json.fmt(.{ .removed = a[1], .installed_preserved = true }, .{})});
        return out.print("Removed {s}. Installed trees remain usable; restore this marketplace to update them.\n", .{a[1]});
    }
    const prev = if (add) null else try get(s, dir, a[1]);
    const cat = try archive.catalog(s, if (prev) |c| c.origin else a[1], if (prev) |c| c.tracking_ref else null);
    if (!add and !m.eq(cat.name, a[1])) return error.MarketplaceIdentityChanged;
    var f = try dir.createFileAtomic(r.io, try key(r, cat.name), .{ .replace = !add, .permissions = .fromMode(0o600) });
    defer f.deinit(r.io);
    try f.file.writeStreamingAll(r.io, try std.json.Stringify.valueAlloc(r.a, cat, .{}));
    if (add) try f.link(r.io) else try f.replace(r.io);
    return out.print("{f}\n", .{std.json.fmt(cat, .{ .escape_unicode = true })});
}
