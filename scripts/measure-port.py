#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
"""One warm local sample. Retain commands and scope with every measurement."""
from pathlib import Path
import json
import os
import platform
import subprocess
import time

ROOT = Path(__file__).resolve().parents[1]
GO = ROOT / ".agents/plans/go-source"
SCRATCH = ROOT / ".agents/plans"


def sample(command, env=None):
    start = time.perf_counter()
    subprocess.run(command, cwd=ROOT, env=env, check=True)
    return {"seconds": round(time.perf_counter() - start, 6), "command": command}


def lines(paths):
    return {str(p.relative_to(ROOT)): len(p.read_text().splitlines()) for p in sorted(paths)}


def main():
    subprocess.run([str(ROOT / "scripts/reference.py")], cwd=ROOT, check=True)
    version = subprocess.check_output([str(ROOT / "scripts/release.sh"), "build-version"], cwd=ROOT, text=True).strip()
    env = dict(os.environ, GOTOOLCHAIN="local", GOPROXY="off")
    go_build = ["go", "-C", str(GO), "build", "-ldflags=-X github.com/unravel-team/jeeves.Version=" + version, "-o", str(SCRATCH / "go-bin/jeeves"), "./cmd/jeeves"]
    zig_build = ["zig", "build", "-Doptimize=ReleaseSafe", "-Dversion=" + version]
    # Warm both identical build invocations before timing. No cache is cleared.
    for command in (zig_build, go_build):
        subprocess.run(command, cwd=ROOT, env=env, check=True)
    result = {"host": platform.platform(), "machine": platform.machine(), "version": version,
              "zig": subprocess.check_output(["zig", "version"], text=True).strip(),
              "go": subprocess.check_output(["go", "version"], text=True).strip(),
              "samples": {}}
    for key, command in (("zig_compile", zig_build), ("go_compile", go_build), ("zig_check", ["make", "check"]), ("zig_test", ["make", "test"]), ("zig_gated_build", ["make", "build"])):
        result["samples"][key] = sample(command, env)
    result["bytes"] = {"zig": (ROOT / "bin/jeeves").stat().st_size, "go": (SCRATCH / "go-bin/jeeves").stat().st_size}
    for key, binary in (("zig_contracts", ROOT / "bin/jeeves"), ("go_contracts", SCRATCH / "go-bin/jeeves")):
        contracts_env = dict(env, JEEVES_TEST_BINARY=str(binary))
        result["samples"][key] = sample(["go", "-C", str(GO), "test", "./...", "-count=1"], contracts_env)
    result["zig_source_lines"] = lines((ROOT / "src").glob("*.zig"))
    result["go_source_lines"] = lines([p for base in (GO, GO / "cmd/jeeves", GO / "internal/harness") for p in base.glob("*.go") if not p.name.endswith("_test.go")])
    result["go_test_lines"] = lines([p for base in (GO, GO / "cmd/jeeves", GO / "internal/harness") for p in base.glob("*_test.go")])
    result["python_test_lines"] = lines((ROOT / "scripts").glob("test-*.py"))
    result["zig_asset_lines"] = lines((ROOT / "src/assets").iterdir())
    output = SCRATCH / "port-measurements.json"
    output.write_text(json.dumps(result, indent=2) + "\n")
    print(json.dumps({k: result[k] for k in ("host", "machine", "version", "zig", "go", "samples", "bytes")}, indent=2))
    print("Raw source inventories:", output)


if __name__ == "__main__":
    main()
