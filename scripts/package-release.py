#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
"""Build local release assets. Never install, tag, or publish."""
import argparse
import gzip
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tarfile
import tempfile

ROOT = Path(__file__).resolve().parents[1]
PLUGINS = ('spring_cleaning', 'session_learning')


def check_versions(root):
    command = ['git', '--no-optional-locks']
    if not (root/'.git').exists():
        git_dir = subprocess.check_output(['jj', '--ignore-working-copy', 'git', 'root'], cwd=root, text=True).strip()
        command += ['--git-dir', git_dir, '--work-tree', str(root)]

    def git(*args):
        return subprocess.check_output([*command, *args], cwd=root)

    catalog = dict(re.findall(r'\.\{ "(\w+)", "(\d+\.\d+\.\d+)" \}', (root/'src/plugin_release.zig').read_text()))
    for plugin in PLUGINS:
        directory = f'plugins/{plugin}'
        manifest = json.loads((root/directory/'.claude-plugin/plugin.json').read_bytes())
        version = manifest['version']
        if manifest['name'] != plugin or catalog.get(plugin) != version:
            raise ValueError(f'{plugin}: manifest and official catalog must agree')
        tag = f'{plugin}-v{version}'
        if tag.encode() not in git('tag', '--list', tag).splitlines():
            continue
        inputs = [directory, 'plugins/common', 'build.zig', 'build.zig.zon', 'scripts/package-release.py']
        # The build copies the working tree, including files unknown to Git.
        if (git('diff', '--no-ext-diff', '--no-textconv', f'refs/tags/{tag}', '--', *inputs)
                or git('ls-files', '--others', '--', *inputs)):
            raise ValueError(f'{tag}: tagged inputs changed; bump the plugin version')


def package(dest, name, version, members):
    dest.mkdir(parents=True, exist_ok=True)
    archive = dest / f'{name}-{version}-darwin_arm64.tar.gz'
    with tempfile.TemporaryFile(dir=dest) as raw:
        with gzip.GzipFile(filename='', fileobj=raw, mode='wb', mtime=0) as gz, \
                tarfile.open(fileobj=gz, mode='w', format=tarfile.USTAR_FORMAT) as tar:
            for path, member, mode in members:
                info = tar.gettarinfo(str(path), arcname=member)
                info.mtime = 0
                info.mode, info.uid, info.gid, info.uname, info.gname = mode, 0, 0, '', ''
                with path.open('rb') as source:
                    tar.addfile(info, source)
        raw.seek(0)
        data = raw.read()
    digest = hashlib.sha256(data).hexdigest()
    if name in PLUGINS and archive.exists() and archive.read_bytes() != data:
        raise ValueError(f'{archive.name}: refusing to replace different plugin bytes')
    archive.write_bytes(data)
    (dest / 'SHA256SUMS').write_text(f'{digest}  {archive.name}\n')
    print(archive)


def main(dest):
    check_versions(ROOT)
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
            manifest = json.loads((root/'.claude-plugin/plugin.json').read_bytes())
            version = manifest['version']
            package(dest / f'{plugin}-v{version}', plugin, version,
                    [(p, p.relative_to(root).as_posix(), 0o755 if os.access(p, os.X_OK) else 0o644)
                     for p in sorted(root.rglob('*')) if p.is_file()])


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, default=ROOT/'dist')
    main(parser.parse_args().output)
