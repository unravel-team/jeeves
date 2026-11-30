#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
"""Measure local gates without installing tools or touching an operational home."""
import json
from pathlib import Path
import platform
import os
import statistics
import subprocess
import time

ROOT = Path(__file__).resolve().parents[1]


def run(argv):
    start = time.perf_counter()
    subprocess.run(argv, cwd=ROOT, check=True, env=dict(os.environ, GOTOOLCHAIN="local", GOPROXY="off"))
    return round(time.perf_counter() - start, 6)


def warm(argv):
    values = [run(argv) for _ in range(3)]
    return {"runs_seconds": values, "median_seconds": statistics.median(values)}


run(["make", "clean-cache"])
results = {"machine": platform.platform(), "zig_version": subprocess.check_output(["zig", "version"], text=True).strip()}
results["zig_cold_local_make_build_seconds"] = run(["make", "build"])
results["zig_warm_make_build"] = warm(["make", "build"])
results["zig_warm_make_test"] = warm(["make", "test"])
results["zig_warm_make_check"] = warm(["make", "check"])
results["go_version"] = subprocess.check_output(["go", "version"], text=True).strip()
go_build = ["go", "-C", ".agents/plans/go-source", "build", "-o",
            "../go-bin/jeeves", "./cmd/jeeves"]
results["go_warm_full_build"] = warm(go_build)
results["zig_go_comparison_suite"] = warm(["./scripts/test-cli.py", "bin/jeeves", ".agents/plans/go-bin/jeeves"])
results["binary_bytes"] = {"zig_release_safe": (ROOT / "bin/jeeves").stat().st_size,
                           "go_default_full_cli": (ROOT / ".agents/plans/go-bin/jeeves").stat().st_size}
results["zig_production_lines"] = {str(p.relative_to(ROOT)): len(p.read_text().splitlines()) for p in sorted((ROOT / "src").glob("*.zig"))}
(ROOT / ".agents/plans/measurements.json").write_text(json.dumps(results, indent=2) + "\n")
print(json.dumps(results, indent=2))
