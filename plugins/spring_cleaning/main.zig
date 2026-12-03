// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
pub fn main(init: std.process.Init) void {
    @import("src/plugin_inventory.zig").pluginMain(init);
}
