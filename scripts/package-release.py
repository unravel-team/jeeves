#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
"""Build local, versioned macOS archives. Never install, tag, or publish."""
from pathlib import Path
import hashlib
import os
import subprocess
import tempfile
import shutil
import tarfile

ROOT = Path(__file__).resolve().parents[1]


def main():
    version = subprocess.check_output([str(ROOT / "scripts/release.sh"), "build-version"], cwd=ROOT, text=True).strip()
    dist = ROOT / "dist"
    dist.mkdir(exist_ok=True)
    sums = []
    # Build outside the checkout. Mach-O object paths can survive ReleaseSafe.
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="jeeves-build-") as tmp:
        stage = Path(tmp)
        for name in ("build.zig", "build.zig.zon", "VERSION"):
            shutil.copyfile(ROOT / name, stage / name)
        for name in ("src", "tests"):
            shutil.copytree(ROOT / name, stage / name)
        env = dict(os.environ, ZIG_LOCAL_CACHE_DIR=str(stage / "cache"),
                   ZIG_GLOBAL_CACHE_DIR=str(stage / "global-cache"))
        for arch, target in (("arm64", "aarch64-macos"), ("amd64", "x86_64-macos")):
            prefix = stage / arch
            subprocess.run(["zig", "build", "-Dtarget=" + target, "-Doptimize=ReleaseSafe", "-Dstrip=true", "-Dversion=" + version, "--prefix", str(prefix)], cwd=stage, env=env, check=True)
            archive = dist / f"jeeves_{version}_darwin_{arch}.tar.gz"
            with tarfile.open(archive, "w:gz") as tar:
                for path, name, mode in (
                    (prefix / "bin/jeeves", "jeeves", 0o755),
                    (prefix / "bin/jeeves-spring-clean", "jeeves-spring-clean", 0o755),
                    (prefix / "bin/jeeves-session-learning", "jeeves-session-learning", 0o755),
                    (ROOT / "LICENSE", "LICENSE", 0o644),
                    (ROOT / "NOTICE", "NOTICE", 0o644),
                ):
                    info = tar.gettarinfo(str(path), arcname=name)
                    info.mode, info.uid, info.gid, info.uname, info.gname = mode, 0, 0, "", ""
                    with path.open("rb") as source:
                        tar.addfile(info, source)
            sums.append(f"{hashlib.sha256(archive.read_bytes()).hexdigest()}  {archive.name}\n")
    (dist / "SHA256SUMS").write_text("".join(sums))
    print(f"Local release {version}: two macOS archives and dist/SHA256SUMS (not published)")


if __name__ == "__main__":
    os.chdir(ROOT)
    main()
