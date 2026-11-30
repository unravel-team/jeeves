#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
"""Record one warm L2 sample using disposable acceptance tests only."""
import json
import os
from pathlib import Path
import subprocess
import sys
import time

from importlib.util import module_from_spec, spec_from_file_location

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[1]
spec = spec_from_file_location("layer_measurements", ROOT / "scripts/measure-layer.py")
shared = module_from_spec(spec)
spec.loader.exec_module(shared)
GO = ROOT / ".agents/plans/go-source"
PATTERN = "^(TestRemote.*|TestInstalledGuides|TestIntercomInstalledClient|TestIntakeRequests|TestRequestProjectSelection|TestInterviewNeverBecomesManager|TestIntakeEditor)$"


def suite(binary):
    env = dict(os.environ, JEEVES_TEST_BINARY=str(binary), GOTOOLCHAIN="local", GOPROXY="off")
    start = time.perf_counter()
    subprocess.run(["go", "-C", str(GO), "test", "./cmd/jeeves", "-run", PATTERN, "-count=1"], cwd=ROOT, env=env, check=True)
    return time.perf_counter() - start


if __name__ == "__main__":
    subprocess.run(["./scripts/reference.py"], cwd=ROOT, check=True)
    result = {"reference": (GO / ".reference").read_text().strip(), "cache": "warm local project, global, Go and OS caches; single samples"}
    result["check_seconds"] = shared.timed(["make", "check"])
    result["test_seconds"] = shared.timed(["make", "test"])
    result["gated_build_seconds"] = shared.timed(["make", "build"])
    result["go_build_seconds"] = shared.timed(["go", "-C", str(GO), "build", "-o", "../go-bin/jeeves", "./cmd/jeeves"])
    result["zig_l2_tests_seconds"] = suite(ROOT / "bin/jeeves")
    result["go_l2_tests_seconds"] = suite(ROOT / ".agents/plans/go-bin/jeeves")
    result["zig_binary_bytes"] = (ROOT / "bin/jeeves").stat().st_size
    result["go_binary_bytes"] = (ROOT / ".agents/plans/go-bin/jeeves").stat().st_size
    result["zig_l2_code_lines"] = shared.lines([ROOT / "src" / (name + ".zig") for name in ("assets", "skills", "intake", "intake_editor", "remote", "transport")])
    result["go_l2_code_lines"] = shared.lines([GO / name for name in ("internal/harness/assets.go", "internal/harness/skills.go", "internal/harness/intake.go", "internal/harness/intake_editor.go", "internal/harness/remote.go", "cmd/jeeves/guides.go", "cmd/jeeves/request.go")])
    result["go_l2_test_lines"] = shared.lines([GO / "cmd/jeeves" / (name + "_test.go") for name in ("intercom", "skills", "intake", "intake_editor", "remote", "remote_validation")])
    result["python_cli_test_lines"] = shared.lines([ROOT / "scripts/test-cli.py"])
    output = ROOT / ".agents/plans/l2-measurements.json"
    output.write_text(json.dumps(result, indent=2) + "\n")
    print(json.dumps(result, indent=2))
