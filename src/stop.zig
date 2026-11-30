// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const state = @import("state.zig");
const start = @import("start.zig");
const restart = @import("restart.zig");
const host = @import("terminal_host.zig");

pub const Result = struct {
    phase: []const u8,
    pid: i32 = 0,
    session_id: []const u8 = "",
    window_id: []const u8 = "",
    block_id: []const u8 = "",
    tab_closed: bool = false,
    note: []const u8,
};
fn closeTab(i: Instance, receipt: start.Receipt) !bool {
    if (receipt.pid == 0) {
        const terminal = try host.read(i);
        const observed = try terminal.foreground(receipt.session_id, receipt.block_id);
        const p = observed.foreground;
        const herdr = std.mem.eql(u8, terminal.owned.backend, "herdr");
        if (herdr and !std.mem.eql(u8, observed.location.tab, receipt.window_id)) return i.r.fail("manager pane changed tabs; inspect the terminal", .{});
        const raw_foreground = if (observed.raw == .object) observed.raw.object.get("foreground") else null;
        const empty = if (raw_foreground) |value| value == .null else false;
        if (!empty) {
            const program = std.fs.path.basename(if (p.argv0.len != 0) p.argv0 else p.name);
            const shell = std.mem.trimStart(u8, program, "-");
            const known_shells = [_][]const u8{ "sh", "bash", "zsh", "fish", "dash", "ksh", "csh", "tcsh" };
            var is_shell = false;
            for (known_shells) |name| {
                if (std.mem.eql(u8, name, shell)) {
                    is_shell = true;
                    break;
                }
            }
            if (!is_shell or p.pid <= 1 or !(observed.is_pane_shell orelse true)) return false;
        }
    }
    try (try host.mutation(i)).closeTab(receipt.session_id, receipt.window_id, receipt.block_id);
    return true;
}
/// Stops the live main manager, or clears what a dead one left behind.
/// It launches nothing and leaves deputies, workers, and tasks alone.
pub fn run(i: Instance) !Result {
    const r = i.r;
    try @import("deputies.zig").mainOnly(i);
    const held = try state.lock(r, try i.state("startup.lock"), true);
    defer held.close(r.io);
    const path = try i.state("manager.json");
    var receipt: start.Receipt = if (try r.read(path)) |bytes| try r.json(start.Receipt, bytes) else .{};
    receipt.pid = 0;
    const live = try start.inspect(i);
    if (live.manager) |manager| {
        if (std.mem.eql(u8, host.callerPane(i), manager.block_id)) return r.fail("stop cannot run inside the manager pane; run it from another terminal", .{});
        // Validate the live candidate without changing the receipt on refusal.
        receipt = (try restart.target(i, manager, 0, "")).receipt;
    } else if (receipt.phase.len == 0) return .{ .phase = "not-running", .note = "No live manager and no startup receipt; nothing changed." };
    const tab = try restart.retire(i, receipt, "the manager tab stays open");
    const note = if (receipt.pid != 0) "Terminated the manager and removed its startup receipt." else "No live manager; removed the stale startup receipt.";
    var result: Result = .{
        .phase = if (receipt.pid != 0) "stopped" else "cleared",
        .pid = receipt.pid,
        .session_id = receipt.session_id,
        .window_id = receipt.window_id,
        .block_id = receipt.block_id,
        .note = note,
    };
    if (tab) {
        result.tab_closed = closeTab(i, receipt) catch |err| {
            const detail = r.diagnostic orelse @import("errors.zig").reason(err);
            result.note = try std.fmt.allocPrint(r.a, "{s} Could not close the tab: {s}", .{ note, detail });
            r.diagnostic = null;
            return result;
        };
        if (!result.tab_closed) result.note = "No live manager; removed the stale startup receipt. Left the tab open because its foreground work is not a confirmed shell.";
    }
    return result;
}
