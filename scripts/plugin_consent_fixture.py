# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
import errno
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
                if not sent and b'Type yes to confirm:' in tty:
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


def link(binary, home, package):
    # All authority and package receipts stay in the disposable login home.
    approve(binary, dict(HOME=str(home), PATH='/usr/bin:/bin'), 'plugin', 'link', package)


if __name__ == '__main__':
    binary, home, package = sys.argv[1:]
    link(binary, Path(home), Path(package))
