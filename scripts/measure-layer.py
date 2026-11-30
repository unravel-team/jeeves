#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
"""Record one warm-local foundation sample, without clearing caches or installing."""
import json
import os
import platform
from pathlib import Path
import subprocess
import time

ROOT = Path(__file__).resolve().parents[1]
GO = ROOT / ".agents/plans/go-source"


def timed(args):
    started = time.perf_counter()
    subprocess.run(args, cwd=ROOT, check=True, env=dict(os.environ, GOTOOLCHAIN="local", GOPROXY="off"))
    return time.perf_counter() - started


def lines(paths):
    return {str(p.relative_to(ROOT)): len(p.read_text().splitlines()) for p in paths}


if __name__ == "__main__":
    subprocess.run(["./scripts/reference.py"], cwd=ROOT, check=True)
    result = {"reference": (GO / ".reference").read_text().strip(), "cache": "warm local project, global, Go and OS caches; single samples",
              "machine": platform.platform(), "zig_version": subprocess.check_output(["zig", "version"], text=True).strip(),
              "go_version": subprocess.check_output(["go", "version"], text=True).strip()}
    result["check_seconds"] = timed(["make", "check"])
    result["test_seconds"] = timed(["make", "test"])
    result["gated_build_seconds"] = timed(["make", "build"])
    result["zig_binary_bytes"] = (ROOT / "bin/jeeves").stat().st_size
    result["go_build_seconds"] = timed(["go", "-C", str(GO), "build", "-o", "../go-bin/jeeves", "./cmd/jeeves"])
    result["go_binary_bytes"] = (ROOT / ".agents/plans/go-bin/jeeves").stat().st_size
    env = dict(os.environ, JEEVES_TEST_BINARY=str(ROOT / ".agents/plans/go-bin/jeeves"), GOTOOLCHAIN="local", GOPROXY="off")
    started = time.perf_counter()
    subprocess.run(["go", "-C", str(GO), "test", "./cmd/jeeves", "-run", "^(TestRuntime|TestStatusAndTasksViews)$", "-count=1"], cwd=ROOT, env=env, check=True)
    result["go_l1_tests_seconds"] = time.perf_counter() - started
    result["zig_code_lines"] = lines(sorted((ROOT / "src").glob("*.zig")))
    result["zig_test_lines"] = lines([ROOT / "scripts/test-cli.py", ROOT / "scripts/fixtures/rex.py"])
    result["go_code_lines"] = lines([GO / name for name in (
        "cmd/jeeves/main.go", "cmd/jeeves/views.go", "cmd/jeeves/table.go", "cmd/jeeves/terminal.go",
        "internal/harness/instance.go", "internal/harness/detection.go", "internal/harness/state.go",
        "internal/harness/tasks.go", "internal/harness/start.go", "internal/harness/watch.go")])
    result["go_test_lines"] = lines([GO / name for name in ("cmd/jeeves/main_test.go", "cmd/jeeves/runtime_test.go", "cmd/jeeves/views_test.go", "cmd/jeeves/testdata/rex/main.go")])
    output = ROOT / ".agents/plans/l1-measurements.json"
    output.write_text(json.dumps(result, indent=2) + "\n")
    print(json.dumps(result, indent=2))
