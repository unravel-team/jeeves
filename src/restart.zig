// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const state = @import("util").files;
const start = @import("start.zig");
const host = @import("terminal_host.zig");
const deputies = @import("deputies.zig");
const eql = std.mem.eql;
extern "c" fn setsid() c_int;
fn committedHandoff(i: Instance) !void {
    const r = i.r;
    const file = if (i.deputy.len == 0) "handoff.md" else try std.fmt.allocPrint(r.a, "handoff-{s}.md", .{i.deputy});
    const relative = try std.mem.concat(r.a, u8, &.{ "projects/jeeves/", file });
    const path = try @import("reports.zig").reportPath(i, &.{ "jeeves", file });
    const bytes = (try r.read(path)) orelse "";
    if (std.mem.trim(u8, bytes, " \t\r\n").len == 0) return r.fail("write and commit nonempty {s} before restarting", .{relative});
    const parent = (if (try @import("vcs.zig").useJJ(i, i.root)) i.command(i.config.tools.jj, &.{ "--ignore-working-copy", "file", "show", "-r", "@-", relative }) else i.command(i.config.tools.git, &.{ "show", try std.mem.concat(r.a, u8, &.{ "HEAD:", relative }) })) catch return r.fail("commit {s} before restarting", .{relative});
    if (!eql(u8, bytes, parent)) return r.fail("commit {s} before restarting", .{relative});
}
pub const Target = struct { receipt: start.Receipt, birth: []const u8 };
pub fn target(i: Instance, candidate: start.Receipt, expected: i32, stamp: []const u8) !Target {
    const r = i.r;
    var receipt = candidate;
    const selected = (try host.selection(i)).terminal;
    const s = try deputies.coordinationSession(i);
    if (receipt.terminal.backend.len == 0) return r.fail("manager receipt has no terminal ownership; run 'jeeves start' to refresh the receipt, then retry restart", .{});
    if (!receipt.terminal.same(selected)) return r.fail("manager receipt is outside pinned terminal ownership", .{});
    if (!eql(u8, s.session_id, receipt.session_id) or receipt.block_id.len == 0 or receipt.window_id.len == 0) return r.fail("recorded manager is not live; inspect before restarting", .{});
    const terminal = try host.read(i);
    const pane = try terminal.requireSolePane(s, receipt.window_id, receipt.block_id, i.config.rex.manager_tab);
    const foreground = try terminal.foreground(s.session_id, pane);
    const p = foreground.foreground;
    if (p.pid <= 1 or !start.managerAlive(i, p.pid) or !eql(u8, p.cwd, i.root) or !try start.managerProgramMatches(i, p.argv0, p.pid, receipt.session_id, receipt.block_id) or (expected != 0 and expected != p.pid) or (receipt.pid != 0 and receipt.pid != p.pid)) return r.fail("recorded manager is not live or matching; inspect before restarting", .{});
    const pid = try std.fmt.allocPrint(r.a, "{d}", .{p.pid});
    const comm = try i.command("/bin/ps", &.{ "-p", pid, "-o", "comm=" });
    if (!try start.managerProgramMatches(i, std.mem.trim(u8, comm, " \t\r\n"), p.pid, receipt.session_id, receipt.block_id)) return r.fail("OS process does not match configured manager; refusing signal", .{});
    const birth = std.mem.trim(u8, try i.command("/bin/ps", &.{ "-p", pid, "-o", "lstart=" }), " \t\r\n");
    if (birth.len == 0 or (stamp.len != 0 and !eql(u8, birth, stamp))) return r.fail("manager PID was replaced; refusing signal", .{});
    receipt.pid = p.pid;
    return .{ .receipt = receipt, .birth = birth };
}
pub const Result = union(enum) {
    requested: struct { helper_pid: i32, log: []const u8 },
    replaced: start.Receipt,
    pub fn jsonStringify(v: Result, j: *std.json.Stringify) !void {
        switch (v) {
            .requested => |value| try j.write(value),
            .replaced => |value| try j.write(value),
        }
    }
};
pub fn run(i: Instance, finish_pid: i32, stamp: []const u8) !Result {
    const r = i.r;
    if (finish_pid != 0) {
        if (setsid() < 0) return error.DetachFailed;
    }
    return restart(i, finish_pid, stamp) catch |err| {
        if (finish_pid != 0) state.atomicJSON(r, try i.state("restart.json"), .{ .phase = "failed", .manager_pid = finish_pid, .@"error" = r.diagnostic orelse @import("errors.zig").reason(err), .finished_at = r.now() }) catch {};
        return err;
    };
}
fn pause(i: Instance, deadline: f64, comptime message: []const u8) !void {
    if (i.r.now() >= deadline) return i.r.fail(message ++ ": context deadline exceeded", .{});
    try std.Io.sleep(i.r.io, .fromMilliseconds(50), .awake);
}
/// Ends a recorded manager: terminates `receipt.pid` when it is set, waits for the
/// manager's jobs, and removes the receipt. Returns true when the recorded tab
/// still exists unaltered, so the caller can close it. The caller holds startup.lock.
pub fn retire(i: Instance, receipt: start.Receipt, birth: []const u8, comptime outcome: []const u8) !bool {
    const r = i.r;
    const deadline = r.now() + (i.config.restart.timeout_seconds orelse 60);
    if (receipt.pid > 1) {
        _ = try target(i, receipt, receipt.pid, birth);
        try std.posix.kill(receipt.pid, .TERM);
        while (start.managerAlive(i, receipt.pid)) try pause(i, deadline, "old manager did not exit; " ++ outcome);
    }
    const job_locks = [_][]const u8{ "watch.lock", "events.lock" };
    var locks: [job_locks.len]std.Io.File = undefined;
    var acquired: usize = 0;
    defer for (locks[0..acquired]) |f| f.close(r.io);
    for (job_locks) |name| {
        const path = try i.state(name);
        while (true) {
            if (try state.tryLock(r, path)) |f| {
                locks[acquired] = f;
                acquired += 1;
                break;
            }
            try pause(i, deadline, "old manager jobs still hold locks; " ++ outcome);
        }
    }
    var tab = false;
    const terminal = try host.read(i);
    if (receipt.block_id.len != 0 and !receipt.terminal.same(terminal.owned)) return r.fail("manager receipt is outside pinned terminal ownership", .{});
    for (try terminal.groups()) |group| if (eql(u8, group.session_id, receipt.session_id)) {
        const s = try terminal.snapshot(group.session_id);
        for (s.windows) |w| if (eql(u8, w.window_id, receipt.window_id)) {
            _ = try terminal.requireSolePane(s, receipt.window_id, receipt.block_id, i.config.rex.manager_tab);
            tab = true;
        };
    };
    if (!tab and receipt.block_id.len != 0 and !try terminal.gone(receipt.block_id)) return r.fail("manager pane moved; inspect before retrying", .{});
    return tab;
}
pub fn removeReceipt(i: Instance) !void {
    const r = i.r;
    const manager_path = try i.state("manager.json");
    std.Io.Dir.cwd().deleteFile(r.io, manager_path) catch |err| switch (err) {
        error.FileNotFound => {},
        else => return r.failPath("remove", manager_path, err),
    };
}
fn restart(i: Instance, finish_pid: i32, stamp: []const u8) !Result {
    const r = i.r;
    if (i.deputy.len != 0 and (try r.read(try i.state("projects.json"))) == null) return r.fail("Only the main manager or a registered deputy can restart", .{});
    const ownership = if (i.deputy.len != 0) try state.lock(r, try r.path(&.{ i.base_state, "ownership.lock" }), true) else null;
    defer if (ownership) |lock| lock.close(r.io);
    const epics = if (i.deputy.len != 0) try deputies.initiatives(i) else null;
    const held = try state.lock(r, try i.state("startup.lock"), true);
    defer held.close(r.io);
    try committedHandoff(i);
    const candidate = (try start.readReceipt(i)) orelse start.Receipt{};
    const t = try target(i, candidate, finish_pid, stamp);
    const receipt = t.receipt;
    if (finish_pid == 0) {
        const log_path = try i.state("restart.log");
        try state.atomicBytes(r, log_path, "");
        const log = std.Io.Dir.cwd().openFile(r.io, log_path, .{ .mode = .write_only }) catch |err| return r.failPath("open", log_path, err);
        defer log.close(r.io);
        var env = try @import("process.zig").cleanEnv(r);
        if (epics != null) try env.put("JEEVES_DEPUTY", i.deputy);
        try state.atomicJSON(r, try i.state("restart.json"), .{ .phase = "requested", .manager_pid = receipt.pid, .started_at = r.now() });
        const child = try std.process.spawn(r.io, .{
            .argv = &.{ try std.process.executablePathAlloc(r.io, r.a), "--home", i.root, "restart", "--finish-pid", try std.fmt.allocPrint(r.a, "{d}", .{receipt.pid}), "--finish-start", t.birth },
            .cwd = .{ .path = i.root },
            .environ_map = &env,
            .stdin = .ignore,
            .stdout = .{ .file = log },
            .stderr = .{ .file = log },
        });
        // POSIX child identity is a PID, not an owned descriptor. The helper outlives
        // this invocation and reports its own result in restart.json and restart.log.
        return .{ .requested = .{ .helper_pid = child.id.?, .log = log_path } };
    }
    const prompt = if (epics != null) try start.managerPrompt(i) else "";
    if (try retire(i, receipt, t.birth, "no replacement launched")) try (try host.mutation(i)).closeTab(receipt.session_id, receipt.window_id, receipt.block_id, i.config.rex.manager_tab);
    try removeReceipt(i);
    const result = if (epics) |ids| try deputies.launch(i, try deputies.coordinationSession(i), ids, prompt) else try start.startLocked(i, false);
    if (!eql(u8, result.phase, "launched")) return r.fail("old manager still visible in the terminal; inspect before retrying", .{});
    try state.atomicJSON(r, try i.state("restart.json"), .{ .phase = "replaced", .old_manager_pid = receipt.pid, .finished_at = r.now(), .close_error = null });
    return .{ .replaced = result };
}
