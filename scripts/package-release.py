#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
"""Build local release assets. Never install, tag, or publish."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tarfile
import tempfile

ROOT = Path(__file__).resolve().parents[1]
PLUGINS = ('spring_cleaning', 'session_learning')


def package(dest, name, version, members):
    dest.mkdir(parents=True, exist_ok=True)
    archive = dest / f'{name}-{version}-darwin_arm64.tar.gz'
    with tarfile.open(archive, 'w:gz', format=tarfile.USTAR_FORMAT) as tar:
        for path, member, mode in members:
            info = tar.gettarinfo(str(path), arcname=member)
            info.mode, info.uid, info.gid, info.uname, info.gname = mode, 0, 0, '', ''
            with path.open('rb') as source:
                tar.addfile(info, source)
    digest = hashlib.sha256(archive.read_bytes()).hexdigest()
    (dest / 'SHA256SUMS').write_text(f'{digest}  {archive.name}\n')
    print(archive)


def main(dest):
    version = subprocess.check_output([ROOT / 'scripts/release.sh', 'build-version'], cwd=ROOT, text=True).strip()
    # ReleaseSafe Mach-O binaries can retain build paths. Do not build in the checkout.
    with tempfile.TemporaryDirectory(dir='/tmp', prefix='jeeves-build-') as tmp:
        stage = Path(tmp)
        for name in ('build.zig', 'build.zig.zon', 'VERSION', 'install.sh'):
            shutil.copyfile(ROOT / name, stage / name)
        for name in ('src', 'tests', 'plugins'):
            shutil.copytree(ROOT / name, stage / name)
        prefix = stage / 'arm64'
        subprocess.run(['zig', 'build', 'install', *(p.replace('_', '-') for p in PLUGINS),
                        '-Dtarget=aarch64-macos', '-Doptimize=ReleaseSafe', '-Dstrip=true',
                        '-Dversion=' + version, '--prefix', prefix], cwd=stage, check=True,
                       env=dict(os.environ, ZIG_LOCAL_CACHE_DIR=str(stage/'cache'),
                                ZIG_GLOBAL_CACHE_DIR=str(stage/'global-cache')))
        package(dest, 'jeeves', version, [(prefix/'bin/jeeves', 'jeeves', 0o755),
                                           (ROOT/'LICENSE', 'LICENSE', 0o644), (ROOT/'NOTICE', 'NOTICE', 0o644)])
        for plugin in PLUGINS:
            root = prefix / 'plugins' / plugin
            manifest = json.loads((root/'plugin.json').read_bytes())
            version = manifest['version']
            package(dest / f'{plugin}-v{version}', plugin, version,
                    [(p, p.relative_to(root).as_posix(), 0o755 if os.access(p, os.X_OK) else 0o644)
                     for p in sorted(root.rglob('*')) if p.is_file()])


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, default=ROOT/'dist')
    main(parser.parse_args().output)
