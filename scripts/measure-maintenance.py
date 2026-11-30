#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
"""Measure the L4 slice on synthetic homes with warm caches and no installs."""
import json
import os
import platform
from pathlib import Path
import subprocess
import time

ROOT = Path(__file__).resolve().parents[1]
GO = ROOT / ".agents/plans/go-source"
ENV = dict(os.environ, GOTOOLCHAIN="local", GOPROXY="off")
TESTS = "^(TestHousekeepingInventory|TestLocalChangesDiscoveryRemotesAndTable|TestSessionLearningDispatch|TestSessionLearningExtraction|TestGitLearningPreflight|TestSpringClean.*)$"


def timed(args, **extra):
    start = time.perf_counter()
    subprocess.run(args, cwd=ROOT, env=ENV | extra, check=True)
    return time.perf_counter() - start


def lines(paths):
    return {str(p.relative_to(ROOT)): len(p.read_text().splitlines()) for p in paths}


subprocess.run(["./scripts/reference.py"], cwd=ROOT, check=True)
result = {"reference": (GO / ".reference").read_text().strip(),
          "cache": "warm project, global, Go and OS caches; single samples, no cache reset",
          "machine": platform.platform(), "test_selection": TESTS,
          "zig_version": subprocess.check_output(["zig", "version"], text=True).strip(),
          "go_version": subprocess.check_output(["go", "version"], text=True).strip()}
result["check_seconds"] = timed(["make", "check"])
result["test_seconds"] = timed(["make", "test"])
result["gated_build_seconds"] = timed(["make", "build"])
version = subprocess.check_output(["./scripts/release.sh", "build-version"], text=True).strip()
result["zig_warm_artifact_seconds"] = timed(["zig", "build", "-Doptimize=ReleaseSafe", "-Dversion=" + version])
result["zig_binary_bytes"] = (ROOT / "bin/jeeves").stat().st_size
result["go_build_seconds"] = timed(["go", "-C", str(GO), "build", "-o", "../go-bin/jeeves", "./cmd/jeeves"])
result["go_binary_bytes"] = (ROOT / ".agents/plans/go-bin/jeeves").stat().st_size
for lang, binary in (("zig", ROOT / "bin/jeeves"), ("go", ROOT / ".agents/plans/go-bin/jeeves")):
    result[lang + "_l4_contract_seconds"] = timed(["go", "-C", str(GO), "test", "./cmd/jeeves", "-run", TESTS, "-count=1"], JEEVES_TEST_BINARY=str(binary))
zig = [ROOT / "src" / (name + ".zig") for name in ("inventory", "vcs", "workspaces", "local_changes", "session_learning", "session_extract")]
zig += sorted((ROOT / "src").glob("spring_*.zig"))
go = [GO / "internal/harness" / (name + ".go") for name in ("inventory", "vcs", "workspaces", "git_worktrees", "local_changes", "session_learning", "session_extract")]
go += sorted((GO / "internal/harness").glob("spring_*.go"))
result["zig_domain_lines"] = lines(zig)
result["go_domain_lines"] = lines(go)
result["go_extract_routing_lines"] = lines([GO / "cmd/jeeves/session_learning.go"])
tests = [GO / "cmd/jeeves" / name for name in ("inventory_test.go", "session_learning_test.go", "git_history_test.go")]
tests += sorted((GO / "cmd/jeeves").glob("spring_clean*_test.go"))
result["reused_go_test_lines"] = lines(tests)
result["python_test_lines"] = lines([ROOT / "scripts/test-maintenance.py"])
result["embedded_prompt_lines"] = lines([ROOT / "src/assets/session-learning.md"])
output = ROOT / ".agents/plans/l4-measurements.json"
output.write_text(json.dumps(result, indent=2) + "\n")
print(json.dumps(result, indent=2))
