// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const base = comptime std.mem.trim(u8, @embedFile("VERSION"), " \r\n\t");
    const version = b.option([]const u8, "version", "Embedded CLI version (Make supplies the commit count)") orelse base ++ ".0-unknown";
    const options = b.addOptions();
    options.addOption([]const u8, "version", version);

    const module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    module.addOptions("build_options", options);
    const exe = b.addExecutable(.{ .name = "jeeves", .root_module = module });
    b.installArtifact(exe);

    // Zig's unused-variable, type, and other static diagnostics are errors.
    // Compile without installing an artifact during normal checks.
    const check = b.step("check", "Compile the CLI and tests without installing");
    check.dependOn(&exe.step);
    const unit = b.addTest(.{ .root_module = module });
    check.dependOn(&unit.step);

    const runner = b.addExecutable(.{ .name = "integration-runner", .root_module = b.createModule(.{
        .root_source_file = b.path("tests/integration.zig"),
        .target = target,
        .optimize = optimize,
    }) });
    check.dependOn(&runner.step);
    const clock_module = b.createModule(.{
        .root_source_file = b.path("tests/clock_cli.zig"),
        .target = target,
        .optimize = optimize,
    });
    clock_module.addImport("jeeves", module);
    const clock_cli = b.addExecutable(.{ .name = "jeeves-clock-test", .root_module = clock_module });
    check.dependOn(&clock_cli.step);
    const integration = b.addRunArtifact(runner);
    integration.addArtifactArg(clock_cli);
    if (b.option([]const u8, "oracle", "Absolute reference executable for differential integration")) |oracle| {
        integration.addArg("--oracle");
        integration.addArg(oracle);
    }
    const integration_step = b.step("test-integration", "Run isolated Zig executable integration contracts");
    integration_step.dependOn(&integration.step);

    const tests = b.step("test", "Run unit tests and CLI contract checks");
    tests.dependOn(integration_step);
    tests.dependOn(&b.addRunArtifact(unit).step);
    const version_check = b.addRunArtifact(exe);
    version_check.addArg("--version");
    version_check.expectStdOutEqual(b.fmt("jeeves {s}\n", .{version}));
    version_check.expectStdErrEqual("");
    tests.dependOn(&version_check.step);

    const help_check = b.addRunArtifact(exe);
    help_check.addArg("--help");
    help_check.expectStdOutMatch("Usage: jeeves");
    help_check.expectStdOutMatch("--version");
    help_check.expectStdErrEqual("");
    tests.dependOn(&help_check.step);

    const invalid_check = b.addRunArtifact(exe);
    invalid_check.addArg("--unknown");
    invalid_check.expectExitCode(2);
    invalid_check.expectStdOutEqual("");
    invalid_check.expectStdErrMatch("unexpected arguments; use --help");
    tests.dependOn(&invalid_check.step);

    const scratch = b.root.joinString(b.allocator, ".agents/plans/pwfw37-integration-tests/tmp") catch @panic("out of memory");
    const prepare_scratch = b.addSystemCommand(&.{ "mkdir", "-p", scratch });
    const contracts = b.addSystemCommand(&.{"./scripts/test-cli.py"});
    contracts.setEnvironmentVariable("TMPDIR", scratch);
    contracts.step.dependOn(&prepare_scratch.step);
    contracts.addArtifactArg(exe);
    tests.dependOn(&contracts.step);
    const maintenance = b.addSystemCommand(&.{"./scripts/test-maintenance.py"});
    maintenance.setEnvironmentVariable("TMPDIR", scratch);
    maintenance.step.dependOn(&prepare_scratch.step);
    maintenance.addArtifactArg(exe);
    tests.dependOn(&maintenance.step);
    const installer = b.addSystemCommand(&.{ "python3", "scripts/test-install.py" });
    installer.addArtifactArg(exe);
    tests.dependOn(&installer.step);
    const version_contracts = b.addSystemCommand(&.{"./scripts/test-version.py"});
    version_contracts.setEnvironmentVariable("TMPDIR", scratch);
    version_contracts.step.dependOn(&prepare_scratch.step);
    tests.dependOn(&version_contracts.step);

    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    b.step("run", "Run the CLI; pass arguments after --").dependOn(&run.step);
}
