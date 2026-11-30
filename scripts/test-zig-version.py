#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
"""Make rejects unsupported Zig before compiler calls, including parallel targets."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
MAKE = shutil.which("make")

with tempfile.TemporaryDirectory(prefix="zig-version-") as tmp:
    root = Path(tmp)
    (root / "scripts").mkdir()
    for name in ("Makefile", "build.zig.zon", "scripts/check-zig.sh"):
        shutil.copy2(ROOT / name, root / name)
    tools = root / "tools"
    tools.mkdir()
    for tool in ("sh", "awk"):
        (tools / tool).symlink_to(shutil.which(tool))
    zig = tools / "zig"
    log = root / "calls"
    env = dict(os.environ, PATH=str(tools), CALLS=str(log))
    # Do not inherit a caller's recursive Make flags or jobserver.
    env.pop("MAKEFLAGS", None)
    env.pop("MFLAGS", None)

    def run(*targets):
        log.write_text("")
        return subprocess.run([MAKE, "--no-print-directory", "-j4", *targets],
                              cwd=root, env=env, text=True, capture_output=True)

    def fake(version):
        zig.write_text('#!/bin/sh\nprintf "%s\\n" "$*" >> "$CALLS"\n'
                       f'if [ "$*" = version ]; then echo "{version}"; fi\n')
        zig.chmod(0o755)

    # Include direct commands, aggregate targets, and scripts that invoke Zig.
    targets = ("doctor", "init", "check-zig", "check-format", "check-lint", "check",
               "format", "test-integration", "test-differential", "test-unit", "test",
               "test-all", "build", "install", "compare-go", "check-cross", "measure-layer",
               "measure-l2", "measure-l3", "measure-maintenance", "measure-port", "measure",
               "ci", "dev", "release")
    for version in ("0.16.0", "0.16.99-dev.123+abc", "not-a-version"):
        fake(version)
        for target in targets:
            result = run(target)
            assert result.returncode != 0, (version, target, result)
            assert f"Zig {version} found; required >= 0.17.0." in result.stderr, result
            assert "brew upgrade zig" in result.stderr, result
            assert log.read_text() == "version\n", (target, log.read_text())
    zig.unlink()
    result = run("install")
    assert result.returncode != 0, result
    assert "Zig missing found; required >= 0.17.0." in result.stderr, result

    for version in ("0.17.0", "0.17.1", "0.18.0", "1.0.0", "0.17.0-dev.123+abc"):
        fake(version)
        result = run("check-format", "check-lint")
        assert result.returncode == 0 and not result.stdout and not result.stderr, result
        calls = log.read_text().splitlines()
        assert calls[0] == "version" and calls.count("version") == 1, calls
        assert sorted(calls[1:]) == ["build check", "fmt --check build.zig build.zig.zon src tests"], calls

    # Changing package metadata must change the guard without editing Make or sh.
    metadata = root / "build.zig.zon"
    metadata.write_text(metadata.read_text().replace('"0.17.0"', '"0.18.0"'))
    fake("0.17.1")
    result = run("format")
    assert result.returncode != 0 and "required >= 0.18.0" in result.stderr, result
    assert log.read_text() == "version\n"

print("Make Zig version contracts passed")
