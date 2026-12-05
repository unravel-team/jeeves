# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
import errno
import hashlib
import shutil
import os
from pathlib import Path
import pty
import select
import sys
import tempfile


def approve(binary, env, *args, answer=b'yes\n', code=0):
    # Separate the controlling terminal from stdout: JSON must stay parseable.
    with tempfile.TemporaryFile() as out:
        pid, fd = pty.fork()
        if not pid:
            os.chdir(env['HOME'])
            os.dup2(out.fileno(), 1)
            os.execve(binary, [binary, *map(str, args)], env)
        tty = b''
        sent = False
        try:
            while select.select([fd], [], [], 10)[0]:
                try:
                    part = os.read(fd, 8192)
                except OSError as exc:
                    if exc.errno == errno.EIO:
                        break
                    raise
                if not part:
                    break
                tty += part
                if not sent and b'[y/N]' in tty:
                    os.write(fd, answer)
                    sent = True
            else:
                os.kill(pid, 9)
                raise AssertionError('confirmation timed out')
        finally:
            os.close(fd)
            _, status = os.waitpid(pid, 0)
        assert code == os.waitstatus_to_exitcode(status), tty
        out.seek(0)
        return out.read()


def github_release(home, env, repo, tag, archive, platform="darwin_arm64"):
    """Serve release bytes through a local gh executable, without network or credentials."""
    directory = home / 'release-fixture' / repo / tag
    directory.mkdir(parents=True)
    plugin, version = tag.rsplit('-v', 1)
    asset = directory / f'{plugin}-{version}-{platform}.tar.gz'
    shutil.copyfile(archive, asset)
    digest = hashlib.sha256(asset.read_bytes()).hexdigest()
    (directory / 'SHA256SUMS').write_text(f'{digest}  {asset.name}\n')
    gh = home / 'gh'
    gh.write_text('''#!/bin/sh
set -eu
if [ "$1" = api ]; then exec cat "$HOME/release-list.json"; fi
[ "$1 $2 $4 $6 $8 $9" = "release download --repo --pattern --output -" ]
exec cat "$HOME/release-fixture/${5#github.com/}/$3/$7"
''')
    gh.chmod(0o700)
    env.update(GH_TOKEN='fixture', PATH=f"{home}:{env['PATH']}")
    return asset


def link(binary, home, package):
    # All authority and package receipts stay in the disposable login home.
    approve(binary, dict(HOME=str(home), PATH='/usr/bin:/bin'), 'plugin', 'link', package)


if __name__ == '__main__':
    binary, home, package = sys.argv[1:]
    link(binary, Path(home), Path(package))
