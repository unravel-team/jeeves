#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
"""Measure L3 on disposable fixtures, reusing the pinned Go executable contracts."""
import json
import os
import platform
from pathlib import Path
import subprocess
import time

ROOT = Path(__file__).resolve().parents[1]
GO = ROOT / ".agents/plans/go-source"
CONTRACTS = "^(TestReportCommands|TestNoteValidationLeavesReportsUnchanged|TestConcurrentNotesPreserveEveryEntryAndIndexCount|TestProjectsWatch.*|TestRestart.*|TestWatchdogSchedulingOwnershipAndRecovery)$"
ENV = dict(os.environ, GOTOOLCHAIN="local", GOPROXY="off")


def timed(args, env=ENV):
    start = time.perf_counter()
    subprocess.run(args, cwd=ROOT, env=env, check=True)
    return time.perf_counter() - start


def lines(paths):
    return {str(p.relative_to(ROOT)): len(p.read_text().splitlines()) for p in paths}


if __name__ == "__main__":
    subprocess.run(["./scripts/reference.py"], cwd=ROOT, check=True)
    result = {"reference": (GO / ".reference").read_text().strip(), "machine": platform.platform(),
              "cache": "warm local project, global, Go and OS caches; one sample each", "contracts": CONTRACTS,
              "zig_version": subprocess.check_output(["zig", "version"], text=True).strip(),
              "go_version": subprocess.check_output(["go", "version"], text=True).strip()}
    result["check_seconds"] = timed(["make", "check"])
    result["test_seconds"] = timed(["make", "test"])
    result["gated_build_seconds"] = timed(["make", "build"])
    result["go_build_seconds"] = timed(["go", "-C", str(GO), "build", "-o", "../go-bin/jeeves", "./cmd/jeeves"])
    for language, binary in (("zig", ROOT / "bin/jeeves"), ("go", ROOT / ".agents/plans/go-bin/jeeves")):
        result[language + "_binary_bytes"] = binary.stat().st_size
        result[language + "_l3_contract_seconds"] = timed(["go", "-C", str(GO), "test", "./cmd/jeeves", "-run", CONTRACTS, "-count=1"], dict(ENV, JEEVES_TEST_BINARY=str(binary)))
    result["zig_l3_lines"] = lines([ROOT / ("src/" + name + ".zig") for name in ("reports", "projects_watch", "deputies", "restart", "watchdog", "l3")])
    result["go_l3_lines"] = lines([GO / ("internal/harness/" + name + ".go") for name in ("reports", "projects_watch", "deputies", "restart", "watchdog")] + [GO / ("cmd/jeeves/" + name + ".go") for name in ("reports", "ownership")])
    result["go_l3_test_lines"] = lines([GO / ("cmd/jeeves/" + name + "_test.go") for name in ("reports", "projects_watch", "deputies", "restart", "watchdog")])
    result["python_contract_lines"] = lines([ROOT / "scripts/test-cli.py"])
    (ROOT / ".agents/plans/l3-measurements.json").write_text(json.dumps(result, indent=2) + "\n")
    print(json.dumps(result, indent=2))
