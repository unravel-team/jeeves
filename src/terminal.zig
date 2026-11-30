// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");

/// Inspect stdout, not stdin. Piped output uses the reference's 100 columns.
pub fn stdoutWidth() usize {
    var size: std.posix.winsize = undefined;
    if (std.c.ioctl(std.Io.File.stdout().handle, std.posix.T.IOCGWINSZ, &size) == 0 and size.col > 0) return size.col;
    return 100;
}
