// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const Instance = @import("instance.zig").Instance;
const state = @import("state.zig");
const start = @import("start.zig");
const host = @import("terminal_host.zig");
const deputies = @import("deputies.zig");
const eql = std.mem.eql;
extern "c" fn setsid() c_int;
fn committedHandoff(i: Instance) !void {
    const r = i.r;
    const path = try @import("reports.zig").reportPath(i, &.{ "jeeves", "handoff.md" });
    const bytes = (try r.read(path)) orelse return r.fail("write and commit nonempty projects/jeeves/handoff.md before restarting", .{});
    if (std.mem.trim(u8, bytes, " \t\r\n").len == 0) return r.fail("write and commit nonempty projects/jeeves/handoff.md before restarting", .{});
    const parent = (if (try @import("vcs.zig").useJJ(i, i.root)) i.command(i.config.tools.jj, &.{ "--ignore-working-copy", "file", "show", "-r", "@-", "projects/jeeves/handoff.md" }) else i.command(i.config.tools.git, &.{ "show", "HEAD:projects/jeeves/handoff.md" })) catch return r.fail("commit projects/jeeves/handoff.md before restarting", .{});
    if (!eql(u8, bytes, parent)) return r.fail("commit projects/jeeves/handoff.md before restarting", .{});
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
    const foreground = try (try host.read(i)).foreground(s.session_id, receipt.block_id);
    if (eql(u8, selected.backend, "herdr") and !eql(u8, foreground.location.tab, receipt.window_id)) return r.fail("manager pane changed tabs; refusing signal", .{});
    const p = foreground.foreground;
    var count: usize = 0;
    var matched = false;
    for (s.windows) |w| if (eql(u8, w.window_id, receipt.window_id)) {
        for (w.layers) |layer| for (layer.blocks) |b| {
            count += 1;
            if (eql(u8, b.block_id, receipt.block_id) and eql(u8, w.label, i.config.rex.manager_tab)) matched = true;
        };
    };
    const manager_exe = @import("agents.zig").executable(i.config, i.config.agents.manager.program);
    if (!matched or p.pid <= 1 or !start.managerAlive(i, p.pid) or !eql(u8, p.cwd, i.root) or !eql(u8, std.fs.path.basename(p.argv0), std.fs.path.basename(manager_exe)) or (expected != 0 and expected != p.pid) or (receipt.pid != 0 and receipt.pid != p.pid)) return r.fail("recorded manager is not live or matching; inspect before restarting", .{});
    if (count != 1) return r.fail("manager tab contains other panes; refusing unrelated work", .{});
    const pid = try std.fmt.allocPrint(r.a, "{d}", .{p.pid});
    const comm = try i.command("/bin/ps", &.{ "-p", pid, "-o", "comm=" });
    if (!eql(u8, std.fs.path.basename(std.mem.trim(u8, comm, " \t\r\n")), std.fs.path.basename(manager_exe))) return r.fail("OS process does not match configured manager; refusing signal", .{});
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
    try deputies.mainOnly(i);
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
pub fn retire(i: Instance, receipt: start.Receipt, comptime outcome: []const u8) !bool {
    const r = i.r;
    const deadline = r.now() + (i.config.restart.timeout_seconds orelse 60);
    if (receipt.pid > 1) {
        try std.posix.kill(receipt.pid, .TERM);
        while (start.managerAlive(i, receipt.pid)) try pause(i, deadline, "old manager did not exit; " ++ outcome);
    }
    const job_locks = [_][]const u8{ "watch.lock", "events.lock", "intercom/listen.lock", "projects-watch.lock" };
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
    for (try terminal.groups()) |group| if (eql(u8, group.session_id, receipt.session_id)) {
        const s = try terminal.snapshot(group.session_id);
        for (s.windows) |w| if (eql(u8, w.window_id, receipt.window_id)) {
            var count: usize = 0;
            for (w.layers) |layer| for (layer.blocks) |b| {
                count += 1;
                if (!eql(u8, b.block_id, receipt.block_id)) return r.fail("manager panes changed; inspect the terminal; " ++ outcome, .{});
            };
            if (count != 1 or !eql(u8, w.label, i.config.rex.manager_tab)) return r.fail("manager tab changed; inspect the terminal; " ++ outcome, .{});
            tab = true;
        };
    };
    const manager_path = try i.state("manager.json");
    std.Io.Dir.cwd().deleteFile(r.io, manager_path) catch |err| switch (err) {
        error.FileNotFound => {},
        else => return r.failPath("remove", manager_path, err),
    };
    return tab;
}
fn restart(i: Instance, finish_pid: i32, stamp: []const u8) !Result {
    const r = i.r;
    const held = try state.lock(r, try i.state("startup.lock"), true);
    defer held.close(r.io);
    try committedHandoff(i);
    const candidate: start.Receipt = if (try r.read(try i.state("manager.json"))) |bytes| try r.json(start.Receipt, bytes) else .{};
    const t = try target(i, candidate, finish_pid, stamp);
    const receipt = t.receipt;
    if (finish_pid == 0) {
        const log_path = try i.state("restart.log");
        try state.atomicBytes(r, log_path, "");
        const log = std.Io.Dir.cwd().openFile(r.io, log_path, .{ .mode = .write_only }) catch |err| return r.failPath("open", log_path, err);
        defer log.close(r.io);
        var env = try @import("process.zig").cleanEnv(r);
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
    _ = try retire(i, receipt, "no replacement launched");
    const result = try start.startLocked(i, false);
    if (!eql(u8, result.phase, "launched")) return r.fail("old manager still visible in the terminal; inspect before retrying", .{});
    var close_error: ?[]const u8 = null;
    (try host.mutation(i)).closeTab(receipt.session_id, receipt.window_id, receipt.block_id) catch |err| {
        close_error = r.takeDiagnostic(err);
    };
    try state.atomicJSON(r, try i.state("restart.json"), .{ .phase = "replaced", .old_manager_pid = receipt.pid, .finished_at = r.now(), .close_error = close_error });
    return .{ .replaced = result };
}
