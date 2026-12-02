// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const strip = b.option(bool, "strip", "Remove debug information from installed commands");
    const base = comptime std.mem.trim(u8, @embedFile("VERSION"), " \r\n\t");
    const version = b.option([]const u8, "version", "Embedded CLI version (Make supplies the commit count)") orelse base ++ ".0-unknown";
    const options = b.addOptions();
    options.addOption([]const u8, "version", version);
    options.addOption([]const u8, "installer", @embedFile("install.sh"));

    const module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .strip = strip,
        .target = target,
        .optimize = optimize,
    });
    module.addOptions("build_options", options);
    const exe = b.addExecutable(.{ .name = "jeeves", .root_module = module });
    b.installArtifact(exe);

    const spring_module = b.createModule(.{
        .root_source_file = b.path("src/bin_spring_clean.zig"),
        .strip = strip,
        .target = target,
        .optimize = optimize,
    });
    spring_module.addOptions("build_options", options);
    const spring_exe = b.addExecutable(.{ .name = "jeeves-spring-clean", .root_module = spring_module });
    b.installArtifact(spring_exe);

    const package = b.step("spring-cleaning", "Build the linkable spring_cleaning package in zig-out/plugins");
    const package_module = b.createModule(.{ .root_source_file = b.path("plugins/spring_cleaning/main.zig"), .target = target, .optimize = optimize, .strip = strip });
    package_module.addImport("spring", spring_module);
    const inventory = b.addExecutable(.{ .name = "inventory", .root_module = package_module });
    const package_root = "plugins/spring_cleaning/";
    package.dependOn(&b.addInstallArtifact(inventory, .{ .dest_dir = .{ .override = .{ .custom = package_root ++ "bin" } } }).step);
    inline for (.{ "plugin.json", "skills/spring-clean.md" }) |asset| package.dependOn(&b.addInstallFile(b.path(package_root ++ asset), package_root ++ asset).step);

    const learning_module = b.createModule(.{
        .root_source_file = b.path("src/bin_session_learning.zig"),
        .strip = strip,
        .target = target,
        .optimize = optimize,
    });
    learning_module.addOptions("build_options", options);
    const learning_exe = b.addExecutable(.{ .name = "jeeves-session-learning", .root_module = learning_module });
    b.installArtifact(learning_exe);
    const learning_package = b.step("session-learning", "Build the linkable session_learning package in zig-out/plugins");
    const learning_root = "plugins/session_learning/";
    const entry_module = b.createModule(.{ .root_source_file = b.path(learning_root ++ "main.zig"), .target = target, .optimize = optimize, .strip = strip });
    entry_module.addImport("learning", learning_module);
    const learning_entry = b.addExecutable(.{ .name = "learning", .root_module = entry_module });
    learning_package.dependOn(&b.addInstallArtifact(learning_entry, .{ .dest_dir = .{ .override = .{ .custom = learning_root ++ "bin" } } }).step);
    inline for (.{ "plugin.json", "prompts/review.md" }) |asset| learning_package.dependOn(&b.addInstallFile(b.path(learning_root ++ asset), learning_root ++ asset).step);

    // Zig's unused-variable, type, and other static diagnostics are errors.
    // Compile without installing an artifact during normal checks.
    const check = b.step("check", "Compile all CLIs and tests without installing");
    check.dependOn(&exe.step);
    check.dependOn(&spring_exe.step);
    check.dependOn(&inventory.step);
    check.dependOn(&learning_exe.step);
    check.dependOn(&learning_entry.step);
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

    const clock_learning_module = b.createModule(.{
        .root_source_file = b.path("tests/clock_learning.zig"),
        .target = target,
        .optimize = optimize,
    });
    clock_learning_module.addImport("jeeves_session_learning", learning_module);
    const clock_learning = b.addExecutable(.{ .name = "jeeves-session-learning-clock-test", .root_module = clock_learning_module });
    check.dependOn(&clock_learning.step);

    const integration = b.addRunArtifact(runner);
    integration.addArtifactArg(clock_cli);
    integration.addArtifactArg(spring_exe);
    integration.addArtifactArg(clock_learning);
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

    const spring_version = b.addRunArtifact(spring_exe);
    spring_version.addArg("--version");
    spring_version.expectStdOutEqual(b.fmt("jeeves-spring-clean {s}\n", .{version}));
    spring_version.expectStdErrEqual("");
    tests.dependOn(&spring_version.step);

    const learning_version = b.addRunArtifact(learning_exe);
    learning_version.addArg("--version");
    learning_version.expectStdOutEqual(b.fmt("jeeves-session-learning {s}\n", .{version}));
    learning_version.expectStdErrEqual("");
    tests.dependOn(&learning_version.step);

    const help_check = b.addRunArtifact(exe);
    help_check.addArg("--help");
    help_check.expectStdOutMatch("Usage: jeeves");
    help_check.expectStdOutMatch("--version");
    help_check.expectStdOutMatch("worker");
    help_check.expectStdErrEqual("");
    tests.dependOn(&help_check.step);

    const invalid_check = b.addRunArtifact(exe);
    invalid_check.addArg("--unknown");
    invalid_check.expectExitCode(2);
    invalid_check.expectStdOutEqual("");
    invalid_check.expectStdErrMatch("unexpected arguments; use --help");
    tests.dependOn(&invalid_check.step);

    const scratch = b.root.joinString(b.allocator, ".agents/plans/integration-tests/tmp") catch @panic("out of memory");
    const prepare_scratch = b.addSystemCommand(&.{ "mkdir", "-p", scratch });
    const contracts = b.addSystemCommand(&.{"./scripts/test-cli.py"});
    contracts.setEnvironmentVariable("TMPDIR", scratch);
    contracts.step.dependOn(&prepare_scratch.step);
    contracts.addArtifactArg(exe);
    contracts.addArtifactArg(spring_exe);
    contracts.addArtifactArg(learning_exe);
    tests.dependOn(&contracts.step);
    const plugins = b.addSystemCommand(&.{ "python3", "scripts/test-plugins.py" });
    plugins.addArtifactArg(exe);
    plugins.addArtifactArg(inventory);
    plugins.addArtifactArg(learning_entry);
    tests.dependOn(&plugins.step);
    const maintenance = b.addSystemCommand(&.{"./scripts/test-maintenance.py"});
    maintenance.setEnvironmentVariable("TMPDIR", scratch);
    maintenance.step.dependOn(&prepare_scratch.step);
    maintenance.addArtifactArg(exe);
    maintenance.addArtifactArg(spring_exe);
    maintenance.addArtifactArg(learning_exe);
    tests.dependOn(&maintenance.step);
    const installer = b.addSystemCommand(&.{ "python3", "scripts/test-install.py" });
    // A development build has no comparable version. Exercise self-update from
    // a numbered release so both upgrades and no-ops run in the default suite.
    const installed_options = b.addOptions();
    installed_options.addOption([]const u8, "version", "0.4.122");
    installed_options.addOption([]const u8, "installer", @embedFile("install.sh"));
    const installed_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    installed_module.addOptions("build_options", installed_options);
    installer.addArtifactArg(b.addExecutable(.{ .name = "jeeves", .root_module = installed_module }));
    installer.addArtifactArg(spring_exe);
    installer.addArtifactArg(learning_exe);
    tests.dependOn(&installer.step);
    const version_contracts = b.addSystemCommand(&.{"./scripts/test-version.py"});
    version_contracts.setEnvironmentVariable("TMPDIR", scratch);
    version_contracts.step.dependOn(&prepare_scratch.step);
    tests.dependOn(&version_contracts.step);

    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    b.step("run", "Run the CLI; pass arguments after --").dependOn(&run.step);
}
