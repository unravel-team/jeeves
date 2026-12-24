// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
//! Answers of `jj workspace list`, kept between Housekeeping loads.
//! A jj operation never changes. The list at one operation ID, with one state
//! of the workspace path store, is always the same text. Nothing else is kept:
//! every check for edits or unlanded commits runs jj or Git each time.
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const vcs = @import("vcs.zig");
const Str = []const u8;

const Entry = struct { key: Str, value: Str };
const File = struct { schema: u32 = 0, lists: []Entry = &.{} };

pub const Memo = struct {
    old: std.StringHashMap(Str),
    kept: std.array_list.Managed(Entry),
    changed: bool = false,
    mutex: std.Io.Mutex = .init,

    /// An unreadable file is an empty memo.
    pub fn load(i: Instance) !Memo {
        var memo: Memo = .{ .old = .init(i.r.a), .kept = .init(i.r.a) };
        const bytes = i.r.read(try file(i)) catch null;
        i.r.diagnostic = null;
        const saved = i.r.json(File, bytes orelse return memo) catch return memo;
        if (saved.schema != 1) return memo;
        for (saved.lists) |entry| try memo.old.put(entry.key, entry.value);
        return memo;
    }

    /// `list` runs jj. It runs if the repository has a new operation, or if its key is unreadable.
    pub fn workspaceList(memo: *Memo, i: Instance, root: Str, comptime list: fn (Instance, Str) anyerror!Str) !Str {
        const before = key(i, root) orelse return list(i, root);
        if (memo.old.get(before)) |value| {
            try memo.keep(i, before, value, false);
            return value;
        }
        const value = try list(i, root);
        // An operation that lands during the read makes the answer newer than the key.
        const after = key(i, root) orelse return value;
        if (std.mem.eql(u8, before, after)) try memo.keep(i, before, value, true);
        return value;
    }

    fn keep(memo: *Memo, i: Instance, k: Str, value: Str, new: bool) !void {
        memo.mutex.lockUncancelable(i.r.io);
        defer memo.mutex.unlock(i.r.io);
        try memo.kept.append(.{ .key = k, .value = value });
        memo.changed = memo.changed or new;
    }

    /// Writes only the answers that this load used, and only if they changed.
    /// The memo never creates the state directory. A failed write costs time, not correctness.
    pub fn save(memo: *Memo, i: Instance) void {
        if (!memo.changed and memo.kept.items.len == memo.old.count()) return;
        _ = std.Io.Dir.cwd().statFile(i.r.io, i.base_state, .{}) catch return;
        std.mem.sort(Entry, memo.kept.items, {}, struct {
            fn less(_: void, a: Entry, b: Entry) bool {
                return std.mem.lessThan(u8, a.key, b.key);
            }
        }.less);
        const path = file(i) catch return;
        @import("util").files.atomicJSON(i.r, path, File{ .schema = 1, .lists = memo.kept.items }) catch {};
        i.r.diagnostic = null;
    }
};

fn file(i: Instance) !Str {
    return i.r.path(&.{ i.base_state, "housekeeping-workspace-lists.json" });
}

/// The repository, its one current operation and the state of its path store.
/// Null means that this layout is not the one that this code knows. The caller then asks jj.
fn key(i: Instance, root: Str) ?Str {
    const heads = vcs.directories(i, i.r.path(&.{ root, ".jj/repo/op_heads/heads" }) catch return null) catch {
        i.r.diagnostic = null;
        return null;
    };
    if (heads.len != 1 or heads[0].len != 128 or std.mem.indexOfNone(u8, heads[0], "0123456789abcdef") != null) return null;
    const store = std.Io.Dir.cwd().statFile(i.r.io, i.r.path(&.{ root, ".jj/repo/workspace_store/index" }) catch return null, .{}) catch return null;
    return std.fmt.allocPrint(i.r.a, "{s}\n{s}\n{d} {d} {d}", .{ root, heads[0], store.inode, store.size, store.mtime.nanoseconds }) catch null;
}
