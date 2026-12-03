// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");

// Match the shared Go pattern: BEGIN/END [^-]*PRIVATE KEY, with the first
// valid footer after a valid header. Algorithm names need not be identical.
fn markerEnd(text: []const u8, start: usize) ?usize {
    const dash = std.mem.indexOfScalarPos(u8, text, start, '-') orelse return null;
    if (!std.mem.endsWith(u8, text[start..dash], "PRIVATE KEY") or !std.mem.startsWith(u8, text[dash..], "-----")) return null;
    return dash + 5;
}
pub fn endAt(text: []const u8, start: usize) ?usize {
    if (!std.mem.startsWith(u8, text[start..], "-----BEGIN ")) return null;
    var search = markerEnd(text, start + 11) orelse return null;
    while (std.mem.indexOfPos(u8, text, search, "-----END ")) |at| {
        if (markerEnd(text, at + 9)) |end| return end;
        search = at + 9;
    }
    return null;
}
