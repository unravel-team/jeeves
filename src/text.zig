// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
pub fn space(cp: u21) bool {
    return (cp >= 9 and cp <= 13) or cp == 32 or cp == 0x85 or cp == 0xa0 or cp == 0x1680 or (cp >= 0x2000 and cp <= 0x200a) or cp == 0x2028 or cp == 0x2029 or cp == 0x202f or cp == 0x205f or cp == 0x3000;
}
pub fn trim(s: []const u8) []const u8 {
    var first: ?usize = null;
    var end: usize = 0;
    var at: usize = 0;
    while (at < s.len) {
        const len = std.unicode.utf8ByteSequenceLength(s[at]) catch 1;
        const next = @min(at + len, s.len);
        const cp = std.unicode.utf8Decode(s[at..next]) catch 0xfffd;
        if (!space(cp)) {
            if (first == null) first = at;
            end = next;
        }
        at = next;
    }
    return s[first orelse s.len .. @max(end, first orelse s.len)];
}
