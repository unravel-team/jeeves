#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
from plugin_consent_fixture import approve, github_release
from datetime import datetime, timedelta, timezone
import json
import hashlib
import fcntl
import io
import tarfile
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import unittest

BIN = str(Path(sys.argv.pop(1)).resolve())
PACKAGES = Path(sys.argv.pop(1)).resolve()
FIXTURE = Path(__file__).resolve().parents[1] / 'tests/fixtures/plugins/shell'


class Plugins(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name).resolve()
        self.pkg = self.home / 'fixture'
        shutil.copytree(FIXTURE, self.pkg)
        self.env = dict(HOME=str(self.home), PATH='/usr/bin:/bin:.::', JEEVES_NO_UPDATE_CHECK='1', SECRET_SENTINEL='private')
        self.id = 'sample_inventory'
        self.manifest = self.pkg / 'plugin.json'
        self.entry = self.pkg / 'bin/inventory'

    def call(self, *args, code=0):
        p = subprocess.run([BIN, *map(str, args)], env=self.env, cwd=self.home, capture_output=True, start_new_session=True, timeout=10)
        self.assertEqual(code, p.returncode, p.stderr)
        return p.stdout if code == 0 else p.stderr

    def approve(self, *args, **kwargs):
        return approve(BIN, self.env, *args, **kwargs)

    def test_edit_loop_and_consent(self):
        link = ('plugin', 'link', '--json', self.pkg)
        failure = subprocess.run([BIN, *link], env=self.env, cwd=self.home, capture_output=True, start_new_session=True, timeout=10)
        self.assertEqual((1, b''), (failure.returncode, failure.stderr))
        error = json.loads(failure.stdout)
        self.assertEqual('runtime_error', error['status'])
        self.assertIn('controlling terminal', error['message'])
        self.approve(*link, answer=b'no\n', code=1)
        self.assertEqual([], json.loads(self.call('plugin', '--json', 'list')))
        rc = json.loads(self.approve(*link))
        self.assertIsNone(rc['digest'])
        self.assertEqual(rc, json.loads(self.call('plugin', 'info', self.id, '--json'))['receipt'])
        run = ('plugin', 'run', self.id, 'inventory')
        self.assertEqual(b'sample_inventory: inventory\n', self.call(*run))
        self.entry.write_text('#!/bin/sh\nprintf "%s\\n" "$@" "$PWD" "${SECRET_SENTINEL-absent}" "$PATH"\n')
        self.assertEqual(['inventory', '--', '--json', '$HOME', str(self.home), 'absent', '/usr/bin:/bin'], self.call(*run, '--', '--json', '$HOME').decode().splitlines())
        self.entry.write_text('#!/bin/sh\nexit 42\n')
        self.call(*run, code=42)
        self.entry.write_text('#!/bin/sh\nkill -TERM $$\n')
        self.call(*run, code=143)
        self.entry.chmod(0o600)
        item = json.loads(self.call('plugin', 'list', '--json'))[0]
        self.assertIsNone(item['manifest'])
        self.assertIn('not executable', item['problems'][0])
        removed = json.loads(self.approve('plugin', 'remove', self.id, '--json'))
        self.assertFalse(removed['active'])
        self.assertTrue(self.entry.exists())
        receipt = self.home / '.local/share/jeeves/plugins/.receipts' / (self.id + '.json')
        self.assertEqual(0o600, receipt.stat().st_mode & 0o777)
        self.assertEqual(removed, json.loads(receipt.read_text()))

    def test_operator_tools_and_environment(self):
        tools = self.home / 'operator-bin'
        tools.mkdir()
        tools.chmod(0o775)
        probe = tools / 'operator-probe'
        probe.write_text('#!/bin/sh\n/usr/bin/env\n')
        probe.chmod(0o755)
        self.entry.write_text('#!/bin/sh\nexec operator-probe\n')
        values = dict(USER='operator', LOGNAME='login', TMPDIR=str(self.home), LANG='C',
                      LC_TIME='C', TERM='dumb', TZ='UTC')
        self.env.update(values, PATH=f'{tools}:.:relative::/bin')
        self.approve('plugin', 'link', self.pkg)
        lines = self.call('plugin', 'run', self.id, 'inventory').decode().splitlines()
        for key, value in dict(values, PATH=f'{tools}:/bin').items():
            self.assertIn(f'{key}={value}', lines)
        self.assertFalse(any(line.startswith('SECRET_SENTINEL=') for line in lines))
        instance = self.home / 'no-repositories'
        (instance / 'config').mkdir(parents=True)
        (instance / 'config/jeeves.json').write_text(json.dumps(dict(state_dir=str(self.home/'state'), repositories=dict(root=''))))
        lines = self.call('plugin', 'run', self.id, 'inventory', '--home', instance).decode().splitlines()
        self.assertIn(f'JEEVES_HOME={instance}', lines)
        self.assertFalse(any(line.startswith('JEEVES_REPO_ROOT=') for line in lines))

    def test_spring_package_partial_inventory(self):
        self.approve('plugin', 'link', PACKAGES/'spring_cleaning')
        self.assertIn(b'spring-clean', self.call('skill', 'show', 'spring_cleaning/spring-clean'))
        instance = self.home/'instance'
        (instance/'config').mkdir(parents=True)
        (instance/'repo').mkdir()
        (instance/'config/jeeves.json').write_text(json.dumps(dict(state_dir=str(self.home/'state'), repositories=dict(root='repo'))))
        history = self.home/'.bash_history'
        history.mkdir()  # A directory is not readable history evidence.
        args = ('--home', instance, 'plugin', 'run', 'spring_cleaning', 'inventory', '--section', 'credentials')
        report = json.loads(self.call(*args))
        self.assertFalse(report['summaries']['credentials']['complete'])
        self.assertEqual('partial', report['summaries']['credentials']['read_status'])
        self.assertTrue(report['errors'])
        self.assertTrue(history.is_dir())
        # An installed binary sees only the public environment, even without a core config.
        (instance/'config/jeeves.json').rename(instance/'saved-config')
        direct = subprocess.run([PACKAGES/'spring_cleaning/bin/inventory', 'inventory', '--section', 'skills'],
                                env=dict(self.env, JEEVES_HOME=str(instance)), capture_output=True, check=True)
        self.assertIn('skills', json.loads(direct.stdout)['sections'])
        (instance/'saved-config').rename(instance/'config/jeeves.json')
        self.env['JEEVES_WORKER_NAME'] = 'worker'
        self.assertIn(b'main operator', self.call(*args, code=1))

    def test_learning_freezes_window_until_proven_launch(self):
        pkg = PACKAGES/'session_learning'
        self.approve('plugin', 'link', pkg)
        instance, state, src, receipts, workspace = [
            self.home / n for n in ('instance', 'state', 'sessions', 'receipts', 'workspace')
        ]
        for path in (state, src, receipts, workspace, instance / 'config/plugins'):
            path.mkdir(mode=0o700, parents=True)
        start = datetime.now(timezone.utc).replace(microsecond=0) - timedelta(minutes=638)

        def stamp(minutes):
            return (start + timedelta(minutes=minutes)).strftime('%Y-%m-%dT%H:%M:%SZ')

        since = stamp(0)
        args = (
            'plugin',
            'run',
            'session_learning',
            'extract',
            '--since',
            since,
            '--until',
            stamp(1440),
            '--out',
            self.home / 'extract',
            '--pi-root',
            src,
        )
        self.assertEqual(0, json.loads(self.call(*args))['files'])
        # A controllable br fixture supplies only pending review IDs. The workspace is a real, clean repository.
        br, rex = self.home / 'br', self.home / 'rex'
        br.write_text("""#!/bin/sh
case "$1" in
ready) echo '[]';;
list) if [ -f "$HOME/pending" ]; then echo '[{"id":"job-1","labels":["job:session_learning"]}]'
  elif [ "$2 $3" = '--status in_progress' ] && [ -f "$HOME/issue" ]; then
    if [ "$4" = "--assignee" ] && [ "$5" != "$(cat "$HOME/issue")" ]; then echo '[]'
    else printf '[{"id":"job-1","assignee":"%s"}]' "$(cat "$HOME/issue")"; fi
  else echo '[]'; fi;;
create) while [ "$#" -gt 1 ] && [ "$1" != --assignee ]; do shift; done
  printf '%s' "$2" > "$HOME/issue"; echo bead >> "$HOME/effects"; echo '{"id":"job-1"}';;
show) echo '[{"id":"job-1","status":"open"}]';;
esac
""")
        rex.write_text("""#!/bin/sh
if [ "$2" = -S ]; then
  [ "$3" = unix://local ] || exit 1
  shift 2
fi
case "$2" in
whoami) echo '{"endpoint":"unix://local"}';;
ls) echo '{"sessions":[{"label":"workspace","session_id":"sid"},{"label":"Jeeves","session_id":"coord"}]}';;
api) case "$4" in
server.status) echo '{"host_id":"local"}';;
session.list_blocks) echo '{"blocks":[]}';;
session.view) case "$5" in *coord*) id=coord;; *) id=sid;; esac; printf '{"revision":35,"session_id":"%s","windows":[]}' "$id";;
esac;;
window) echo tab >> "$HOME/effects"; echo '{"window_id":"window","block_ids":["pane"]}';;
esac
""")
        for tool in (br, rex):
            tool.chmod(0o700)
        for args in (
            ['init', '-q'],
            [
                '-c',
                'user.name=Synthetic',
                '-c',
                'user.email=synthetic@example.invalid',
                'commit',
                '-q',
                '--allow-empty',
                '-m',
                'initial',
            ],
        ):
            subprocess.run(['git', *args], cwd=workspace, env=self.env, check=True)
        (instance / 'config/jeeves.json').write_text(
            json.dumps(
                dict(
                    state_dir=str(state),
                    tools=dict(br=str(br), rex=str(rex), pi=shutil.which('true')),
                    agents=dict(worker=dict(program='pi')),
                    identity=dict(name='manager'),
                    repositories=dict(root=str(workspace)),
                )
            )
        )
        config = instance / 'config/plugins/session_learning.json'
        policy = self.home / 'policy'
        policy.write_text('reviewed policy')
        brain = self.home / 'brain'
        brain.mkdir()
        (state / 'watchdog-sessions.jsonl').write_text('{"session_id":"watchdog"}\n')
        state = state / 'plugins/session_learning'
        state.mkdir(mode=0o700, parents=True)
        env = dict(
            self.env,
            JEEVES_HOME=str(instance),
            JEEVES_BIN=BIN,
            JEEVES_PLUGIN_STATE=str(state),
            JEEVES_PLUGIN_CONFIG=str(config),
            JEEVES_PLUGIN_RECEIPTS=str(receipts),
        )

        def tick(minutes, code=0):
            msg = dict(
                api=1,
                id='session_learning',
                hook='watch.tick',
                invocation_id='0' * 32,
                home=str(instance),
                observed_at=stamp(minutes),
            )
            p = subprocess.run(
                [pkg/'bin/learning', 'hook', 'watch.tick'],
                cwd=instance,
                env=env,
                input=json.dumps(msg).encode(),
                capture_output=True,
                timeout=5,
            )
            self.assertEqual(code, p.returncode, p.stderr)
            return json.loads(p.stdout) if not code else p.stderr

        idle = dict(api=1, status='idle')
        self.assertIn(b'missing session learning configuration', tick(0, code=1))
        config.write_text('{}')
        self.assertIn(b'persona', tick(0, code=1))
        settings = dict(
            workspace=str(workspace), persona='learning',
            output_dir=str(self.home / 'private'),
            rem_skill_path=str(policy),
            local_policy=str(policy),
            global_policy=str(policy),
            global_policy_sha256=hashlib.sha256(policy.read_bytes()).hexdigest(),
            sources=dict(pi=str(src), agy=str(brain)),
            tools=dict(rem='rem'),
            initial_since=since,
        )
        config.write_text(json.dumps(settings))
        session = dict(timestamp=stamp(1), message=dict(role='user', content='test evidence'))
        for n in range(0, 121, 10):
            # Real agy conversation IDs come from the brain directory, not the worker wrapper.
            role = ('manager', 'deputy', 'watchdog')[(n // 10) % 3]
            logs = brain / f'conversation-{n}' / '.system_generated/logs'
            logs.mkdir(parents=True)
            (logs / 'transcript.jsonl').write_text(json.dumps(dict(
                type='USER_INPUT', timestamp=stamp(n),
                content=f'<USER_REQUEST>Jeeves automated session v1: {role}\nFollow the brief.</USER_REQUEST>',
            )) + '\n')
            self.assertEqual(idle, tick(n))
        self.assertIn(stamp(120), (state / 'skips.jsonl').read_text())
        self.assertFalse((state / 'events.jsonl').exists())
        session['timestamp'] = stamp(121)
        (src / 'user.jsonl').write_text(json.dumps(session) + '\n')
        (self.home / 'pending').touch()
        for n in range(130, 251, 10):
            self.assertEqual(idle, tick(n))
        (self.home / 'pending').unlink()
        for n in range(251, 371, 10):
            self.assertEqual(idle, tick(n))
        policy.write_text('changed')
        self.assertIn(b'global policy changed', tick(371, code=1))
        policy.write_text('reviewed policy')
        for n in range(380, 500, 10):
            self.assertEqual(idle, tick(n))
        req = tick(500)
        self.assertEqual('review_requested', req['status'])
        self.assertEqual(req, tick(501))
        settings['output_dir'] = str(self.home / 'new-private')
        config.write_text(json.dumps(settings))
        for n in range(502, 622, 10):
            self.assertEqual(idle, tick(n))
        replacement = tick(622)
        self.assertNotEqual(req['run_key'], replacement['run_key'])
        req = replacement
        frozen = json.loads((state / 'runs' / req['run_key'] / 'input.json').read_text())
        self.assertEqual(stamp(120), frozen['since'])
        key = hashlib.sha256(
            json.dumps([str(workspace), frozen['since'], frozen['until']], separators=(',', ':')).encode()
        ).hexdigest()
        self.assertEqual(key, req['run_key'])
        rec = dict(api=1, id='session_learning', digest='0' * 64, run_key=key, bead='job-1', worker_id=None)
        file = receipts / (key + '.json')
        for phase in ('intent', 'unknown'):
            file.write_text(json.dumps(dict(rec, phase=phase)))
            self.assertEqual(idle, tick(623))
            file.unlink()
            self.assertEqual(req, tick(624))
        # Only core may launch. The installed package must reuse the same proposal.
        self.approve('plugin', 'remove', 'session_learning')
        archive = self.home / 'learning.tar.gz'
        with tarfile.open(archive, 'w:gz', format=tarfile.USTAR_FORMAT) as tar:
            for name in ('.claude-plugin/plugin.json', '.jeeves-plugin/plugin.json', 'bin/learning', 'prompts/review.md'):
                tar.add(pkg / name, arcname=name)
        self.assertIn(b'reserved', self.call('plugin', 'install', archive, code=1))
        github_release(self.home, self.env, 'unravel-team/jeeves', 'session_learning-v1.1.1', archive)
        self.call('plugin', 'install', 'session_learning')
        self.assertNotIn(b'review', self.call('plugin', 'discover-skills'))
        watch = ('--home', instance, 'watch', '--checks', '1')
        self.call('--home', instance, 'plugin', 'schedule', 'enable', 'session_learning')
        config = instance / 'config/jeeves.json'
        original = config.read_text()
        config.write_text(json.dumps(dict(json.loads(original), watch=dict(interval_seconds=901))))
        for extra in ([], ['--json']):
            report = subprocess.run([BIN, '--home', instance, 'doctor', *extra], env=self.env, capture_output=True).stdout
            self.assertIn(b'gaps over 15 minutes reset the two-hour quiet window', report)
        config.write_text(original)
        self.call(*watch)
        runs = self.home / '.local/state/jeeves/instances' / hashlib.sha256(os.fsencode(instance)).hexdigest() / 'plugin-jobs/session_learning/runs'
        receipt = json.loads((runs / (key + '.json')).read_text())
        self.assertEqual(('launched', key), (receipt['phase'], receipt['run_key']))
        self.call(*watch)  # New watcher process must consume the prior receipt, not launch again.
        self.assertEqual(frozen['until'], json.loads((state / 'progress.json').read_text())['processed'])
        self.assertEqual(['bead', 'tab'], (self.home / 'effects').read_text().splitlines())

        active = json.loads(self.call('--home', instance, 'tasks', '--json'))['active']
        self.assertEqual([('job-1', 'jeeves')], [(row['id'], row['assignee']) for row in active])
        supervised = json.loads(self.call('--home', instance, 'watchdog'))['tasks']
        self.assertEqual([('job-1', 'manager')], [(row['id'], row['coordinator']) for row in supervised])

    def test_passive_assets_and_owned_loaders(self):
        self.pkg = self.pkg.rename(self.pkg.with_name('fixture-{{home}}'))
        self.entry = self.pkg / 'bin/inventory'
        self.manifest = self.pkg / 'plugin.json'
        self.entry.write_text('#!/bin/sh\ntouch "$HOME/entry-ran"\n')
        value = dict(json.loads(self.manifest.read_text()), skills=[dict(name='guide', file='guide.md')], prompts=[dict(name='brief', file='brief.md')], prerequisites=[dict(kind='executable', value='synthetic-absent')])
        self.manifest.write_text(json.dumps(value))
        (self.pkg/'guide.md').write_text('{{plugin_id}}: {{plugin_root}} {{home}} {{repo_root}}')
        (self.pkg/'brief.md').write_text('Brief for {{home}}')
        self.approve('plugin', 'link', self.pkg)
        item = json.loads(self.call('plugin', 'list', '--json'))[0]
        self.assertEqual(item, json.loads(self.call('plugin', 'info', self.id, '--json')))
        self.assertIn('synthetic-absent', item['problems'][0])
        guide = self.id + '/guide'
        self.assertEqual(f'{self.id}: {self.pkg} {{{{home}}}} {{{{repo_root}}}}', self.call('skill', 'show', guide).decode())
        home = self.home / 'instance'
        (home/'config').mkdir(parents=True)
        (home/'config/jeeves.json').write_text(json.dumps(dict(state_dir=str(self.home/'state'), repositories=dict(root='repo'))))
        self.assertEqual(f'Brief for {home}', self.call('--home', home, 'prompt', 'show', self.id+'/brief').decode())
        self.assertEqual(f'{self.id}: {self.pkg} {home} {home}/repo', self.call('--home', home, 'skill', 'show', guide).decode())
        (home/'config/jeeves.json').write_text(json.dumps(dict(state_dir=str(self.home/'state'), repositories=dict(root=''))))
        self.assertEqual(f'{self.id}: {self.pkg} {home} {{{{repo_root}}}}', self.call('--home', home, 'skill', 'show', guide).decode())
        self.call('doctor', code=1)
        self.assertFalse((self.home/'entry-ran').exists())
        canonical = self.home/'.agents/skills'/('jeeves-plugin-'+self.id+'--guide')
        other = self.home/'.claude/skills'/canonical.name
        self.call('skill', 'setup', guide)
        self.assertIn(b'installed', self.call('skill', 'status', guide))
        self.call('skill', 'remove', guide)
        self.assertFalse(canonical.exists())
        self.call('skill', 'setup', guide)
        (canonical/'SKILL.md').write_text('operator edit')
        self.assertIn(b'unmanaged', self.call('skill', 'status', guide))
        self.call('skill', 'setup', guide, code=1)
        self.call('skill', 'remove', guide, code=1)
        self.approve('plugin', 'remove', self.id)
        self.assertEqual('operator edit', (canonical/'SKILL.md').read_text())
        self.assertFalse(other.exists())
        self.assertFalse((self.home/'entry-ran').exists())

    def archive(self, version, extras=()):
        archive = self.home / (version + '.tar.gz')
        manifest = dict(json.loads(self.manifest.read_text()), version=version)
        with tarfile.open(archive, 'w:gz') as tar:
            for path, kind, data in [('plugin.json', tarfile.REGTYPE, json.dumps(manifest).encode()), ('bin/inventory', tarfile.REGTYPE, self.entry.read_bytes()), *extras]:
                item = tarfile.TarInfo(path)
                item.type, item.size, item.mode = kind, len(data), 0o6755
                tar.addfile(item, io.BytesIO(data))
        return archive, '--sha256', hashlib.sha256(archive.read_bytes()).hexdigest()

    def test_typed_review_receipts_and_recovery(self):
        instance, state = self.home / 'instance', self.home / 'state'
        (instance / 'config').mkdir(parents=True)
        br, rex = self.home / 'br', self.home / 'rex'
        br.write_text("""#!/bin/sh
case "$1" in
create) if [ -f "$HOME/fail-create" ]; then exit 1; fi
  while [ "$#" -gt 1 ] && [ "$1" != --assignee ]; do shift; done
  [ "$2" = "review-owner" ] || exit 1
  echo bead >> "$HOME/effects"; echo '{"id":"job-1"}';;
list) exit 1;;
show) if [ -f "$HOME/shown" ]; then cat "$HOME/shown"; else echo '[{"id":"job-1","status":"open"}]'; fi;;
esac
""")
        rex.write_text("""#!/bin/sh
if [ "$2" = -S ]; then
  [ "$3" = unix://local ] || exit 1
  shift 2
fi
case "$2" in
whoami) echo '{"endpoint":"unix://local"}';;
api) echo '{"host_id":"local"}';;
ls) echo '{"sessions":[{"label":"fixture","session_id":"sid"}]}';;
window) while [ "$1" != -- ]; do shift; done; shift; printf '%s\\000' "$@" > "$HOME/pane"
  echo tab >> "$HOME/effects"; echo '{"window_id":"window","block_ids":["pane"]}';;
esac
""")
        worker = self.home / 'identity-probe'
        worker.write_text("""#!/bin/sh
if [ -z "$JEEVES_PI_BIN" ]; then
  ANTIGRAVITY_CONVERSATION_ID=synthetic-agy "$JEEVES_BIN" worker attach --home "$HOME/instance" || exit 1
fi
while [ "$#" -gt 0 ]; do
  if [ "$1" = --add-dir ]; then shift; echo "$1" >> "$HOME/granted"; fi
  shift
done
printf '%s\\n' "$JEEVES_WORKER_NAME" "$JEEVES_WORKER_SESSION_ID" "$JEEVES_WORKER_PID" "$$" "$REM_PERSONA" "$JEEVES_BIN" "$JEEVES_PI_BIN" > "$HOME/identity"
""")
        for tool in (br, rex, worker):
            tool.chmod(0o700)
        (instance / 'config/jeeves.json').write_text(
            json.dumps(
                dict(
                    state_dir=str(state),
                    repositories=dict(root='repo'),
                    tools=dict(br=str(br), rex=str(rex), pi=str(worker)),
                    identity=dict(name='manager', actor='review-owner'),
                    terminal=dict(backend='rex'),
                    agents=dict(worker=dict(program='pi')),
                )
            )
        )
        manifest = json.loads(self.manifest.read_text())
        manifest.update(
            prompts=[dict(name='review', file='review.md')],
            hooks=[dict(name='watch.tick', effects=['worker.request'])],
            commands=[dict(name='check', home='required', role='main', mode='watch.tick')],
        )
        self.manifest.write_text(json.dumps(manifest))
        self.entry.write_text("""#!/bin/sh
set -eu
[ "$1 $2" = 'hook watch.tick' ]
cat > "$HOME/invocation"
if [ -p "$HOME/pause" ]; then touch "$HOME/entered"; read -r line < "$HOME/pause"; fi
ls "$JEEVES_PLUGIN_RECEIPTS" > "$HOME/receipts"
printf '%s' "$JEEVES_PLUGIN_RECEIPTS" > "$HOME/snapshot-path"
if [ -f "$HOME/excess-stderr" ]; then (sleep 1; touch "$HOME/leaked") & cat "$HOME/excess-stderr" >&2; wait; fi
cat "$HOME/result"
""")
        archive = self.archive('1.0.0', [('review.md', tarfile.REGTYPE, b'Review')])
        self.approve('plugin', 'install', *archive)
        check = ('--home', instance, 'plugin', 'run', self.id, 'check')
        state.mkdir()
        req = dict(api=1, status='idle')
        result = self.home / 'result'
        result.write_text(json.dumps(req))
        self.assertEqual(req, json.loads(self.call(*check)))
        invocation = json.loads((self.home / 'invocation').read_text())
        self.assertRegex(invocation['invocation_id'], '^[0-9a-f]{32}$')
        self.assertEqual(str(instance), invocation['home'])
        self.assertFalse(Path((self.home / 'snapshot-path').read_text()).exists())
        self.assertNotIn('worker_request', invocation)
        pause = self.home / 'pause'
        os.mkfifo(pause)
        with subprocess.Popen(
            [BIN, *map(str, check)],
            env=self.env,
            cwd=self.home,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        ) as running:
            for _ in range(100):
                if (self.home / 'entered').exists():
                    break
                time.sleep(0.02)
            try:
                self.assertTrue((self.home / 'entered').exists())
                self.assertIn(b'busy', self.call(*check, code=1))
            finally:
                if (self.home / 'entered').exists():
                    pause.write_text('resume\n')
            self.assertEqual(req, json.loads(running.communicate(timeout=5)[0]))
        pause.unlink()
        result.write_text('{"api":1,"status":"idle","argv":[]}')
        self.call(*check, code=1)
        self.assertEqual(
            1,
            json.loads(self.call('--home', instance, 'plugin', 'info', self.id, '--json'))['last_tick'][
                'failures'
            ],
        )
        result.write_bytes(b'x' * 16385)
        self.assertIn(b'size limit', self.call(*check, code=1))
        excess = self.home / 'excess-stderr'
        excess.write_bytes(b'x' * 8193)
        self.assertIn(b'size limit', self.call(*check, code=1))
        excess.unlink()
        key = 'a' * 64
        ref = f'runs/{key}/input.json'
        path = state / 'plugins' / self.id / ref
        path.parent.mkdir(parents=True)
        path.write_text('{}')
        path.chmod(0o600)
        req.update(
            status='review_requested',
            run_key=key,
        )
        result.write_text(json.dumps(req))
        self.assertIn(b'workspace and persona required', self.call(*check, code=1))
        config_dir = instance / 'config/plugins'
        config_dir.mkdir()
        (config_dir / (self.id + '.json')).write_text(json.dumps(dict(workspace=str(self.pkg), persona='learning')))
        # Fail closed if the private file becomes a link or the plugin adds fields.
        private = path.rename(path.with_suffix('.saved'))
        path.symlink_to(private)
        self.call(*check, code=1)
        path.unlink()
        private.rename(path)
        for patch in (
            dict(workspace=str(instance)),
            dict(prompt='other'),
            dict(coordinator='other'),
            dict(persona='other'),
            dict(input_ref='../input.json'),
            dict(review_dirs=[str(self.home / 'unapproved')]),
        ):
            result.write_text(json.dumps(dict(req, **patch)))
            self.call(*check, code=1)
        result.write_text(json.dumps(req))
        self.assertFalse((self.home / 'effects').exists())
        fail = self.home / 'fail-create'
        fail.touch()
        self.assertIn(b'br create failed', self.call(*check, code=1))
        fail.unlink()
        receipt = json.loads(self.call(*check))
        self.assertEqual('launched', receipt['phase'])
        self.assertEqual(receipt, json.loads(self.call(*check)))
        self.assertEqual(key + '.json', (self.home / 'receipts').read_text().strip())
        def run_pane():
            argv = (self.home / 'pane').read_bytes().split(b'\0')[:-1]
            subprocess.run(argv, env=self.env, check=True, timeout=10)
        run_pane()
        name, session, owner, pid, persona, cli, pi_cli = (self.home / 'identity').read_text().splitlines()
        self.assertEqual(
            (receipt['worker_id'], pid, 'learning', BIN, BIN), (name, owner, persona, cli, pi_cli)
        )
        self.assertTrue(session)
        self.assertEqual(['bead', 'tab'], (self.home / 'effects').read_text().splitlines())
        runs = (
            self.home
            / '.local/state/jeeves/instances'
            / hashlib.sha256(os.fsencode(instance)).hexdigest()
            / 'plugin-jobs'
            / self.id
            / 'runs'
        )
        durable = runs / (key + '.json')
        durable.write_text(json.dumps(dict(receipt, phase='intent', worker_id=None)))
        instance_config = instance / 'config/jeeves.json'
        original_config = instance_config.read_text()
        moved = json.loads(original_config)
        moved['tools']['br'] = '/usr/bin/false'
        moved['state_dir'] = str(self.home / 'new-state')
        instance_config.write_text(json.dumps(moved))
        evidence = state / 'workers/runs' / (receipt['worker_id'] + '.json')
        complete = evidence.read_text()
        evidence.write_text(json.dumps(dict(json.loads(complete), block_id='')))
        self.assertEqual('unknown', json.loads(self.call(*check))['phase'])
        evidence.write_text(complete)
        job_file = runs.parent / 'jobs' / durable.name
        pending = json.dumps(dict(json.loads(job_file.read_text()), notified=False))
        job_file.write_text(pending)
        events = state / 'events.jsonl'
        original_event = events.read_text()
        events.unlink()
        self.assertEqual(receipt, json.loads(self.call(*check)))
        self.assertEqual(original_event, events.read_text())
        # Crash after appending the event but before recording notification.
        job_file.write_text(pending)
        shown = self.home / 'shown'
        shown.write_text(json.dumps(dict(id='other-job', status='closed')))
        self.assertEqual(receipt, json.loads(self.call(*check)))
        self.assertEqual(original_event, events.read_text())
        self.assertFalse((Path(moved['state_dir']) / 'events.jsonl').exists())
        shown.write_text(json.dumps(dict(id='job-1', status='closed')))
        self.assertEqual('closed', json.loads(self.call(*check))['phase'])
        instance_config.write_text(original_config)
        durable.write_text(json.dumps(dict(receipt, phase='intent', bead=None, worker_id=None)))
        self.assertEqual('unknown', json.loads(self.call(*check))['phase'])
        self.assertEqual(['bead', 'tab'], (self.home / 'effects').read_text().splitlines())
        self.call('plugin', 'remove', self.id)
        self.approve('plugin', 'install', *archive)
        self.assertEqual('unknown', json.loads(self.call(*check))['phase'])
        result.write_text(json.dumps(dict(req, run_key='b' * 64)))
        self.assertIn(b'unknown review receipt', self.call(*check, code=1))
        resolve = ('--home', instance, 'plugin', 'resolve', self.id, key)
        self.assertIn(b'controlling terminal', self.call(*resolve, 'launched', code=1))
        self.approve(*resolve, 'launched')
        self.assertEqual('closed', json.loads(durable.read_text())['phase'])
        durable.write_text(json.dumps(dict(receipt, phase='unknown', bead=None, worker_id=None)))
        self.assertEqual('abandoned', json.loads(self.approve(*resolve, 'abandoned', '--json'))['resolution'])
        self.assertFalse(durable.exists())

        # Exercise agy's actual directory grants, not just the hook decoder.
        settings = json.loads(instance_config.read_text())
        settings['agents']['worker']['program'] = 'agy'
        settings['tools']['agy'] = str(worker)
        instance_config.write_text(json.dumps(settings))
        cfg = config_dir / (self.id + '.json')
        approved = self.home / 'approved'
        unapproved = self.home / 'unapproved'
        workspace = instance / 'fixture'
        workspace.mkdir()
        operator = dict(workspace=str(workspace), persona='learning', sources=dict(pi=str(unapproved)))
        cfg.write_text(json.dumps(dict(operator, review_dirs=['/'])))
        new_key = 'c' * 64
        frozen = path.parents[1] / new_key / 'input.json'
        frozen.parent.mkdir()
        frozen.write_text(json.dumps(dict(review_dirs=[str(unapproved)])))
        frozen.chmod(0o600)
        result.write_text(json.dumps(dict(req, run_key=new_key)))
        self.assertIn(b'unsafe review directory', self.call(*check, code=1))
        self.assertEqual(['bead', 'tab'], (self.home / 'effects').read_text().splitlines())
        cfg.write_text(json.dumps(dict(operator, review_dirs=[str(approved)])))
        self.assertEqual('launched', json.loads(self.call(*check))['phase'])
        run_pane()
        agy_name = (self.home / 'identity').read_text().splitlines()[0]
        agy = json.loads((state / 'workers/runs' / (agy_name + '.json')).read_text())
        self.assertEqual(dict(id='synthetic-agy', path='', source='environment'), agy['native'])
        granted = (self.home / 'granted').read_text().splitlines()
        self.assertIn(str(approved), granted)
        self.assertNotIn(str(unapproved), granted)
        tree = Path(json.loads(self.call('plugin', 'info', self.id, '--json'))['receipt']['root'])
        self.approve('plugin', 'remove', self.id)
        self.assertTrue((tree / 'bin/inventory').is_file())
        time.sleep(1)
        self.assertFalse((self.home / 'leaked').exists())

    @unittest.skipUnless(shutil.which('node'), 'Node not installed')
    def test_pi_management(self):
        self.call('skill', 'setup')
        entry = self.home/'.pi/agent/extensions/jeeves-management/index.ts'
        runner = FIXTURE.parents[2]/'pi-management.mjs'
        for role in ({}, {'JEEVES_WORKER_NAME': 'example-worker'}):
            subprocess.run([shutil.which('node'), runner, entry, BIN], check=True,
                           env=dict(self.env, **role), cwd=self.home, timeout=15)

    def test_management_setup(self):
        catalog = FIXTURE.parents[3]
        self.assertEqual('jeeves', json.loads(self.call('plugin', 'validate', catalog))['plugins'][0]['name'])
        self.call('skill', 'setup')
        plugin = self.home/'.claude/skills/jeeves'
        manifest = json.loads(self.call('plugin', 'validate', plugin))
        self.assertEqual(('jeeves', ['plugin']), (manifest['id'], [s['name'] for s in manifest['skills']]))
        guide = plugin/'skills/plugin/SKILL.md'
        guide.write_text('operator edit')
        self.assertIn(b'unmanaged', self.call('skill', 'status'))
        self.call('skill', 'remove', code=1)
        self.assertEqual('operator edit', guide.read_text())

    def test_portable_skill_archive(self):
        root = self.home / 'portable'
        plugin = root / '.claude-plugin/plugin.json'
        plugin.parent.mkdir(parents=True)
        plugin.write_text(json.dumps(dict(name='sample-guide', version='1.0.0', description='Example guide')))
        skill = root / 'skills/guide/SKILL.md'
        skill.parent.mkdir(parents=True)
        skill.write_text('Read references/note.md')
        ref = skill.parent / 'references/note.md'
        ref.parent.mkdir()
        ref.write_text('Offline reference')
        (root / '.mcp.json').write_text('{}')
        self.assertEqual(['.mcp.json'], json.loads(self.call('plugin', 'validate', root, '--json'))['unsupported'])
        archive = self.home / 'portable.tar.gz'
        subprocess.run(['tar','-czf', archive, '-C', root, '.'],check=True)
        rc = json.loads(self.approve('plugin','install',archive,'--json'))
        self.assertEqual(['.mcp.json'],rc['unsupported'])
        publish=self.snapshot_repo(root)
        sha=publish()
        snapshot=json.loads(self.approve('plugin','install','example/portable','--scope','project','--json'))
        self.assertEqual(sha,snapshot['commit'])
        self.assertEqual('Offline reference',(Path(snapshot['root'])/'skills/guide/references/note.md').read_text())
        shutil.rmtree(root)
        self.assertEqual('Offline reference',(Path(rc['root'])/'skills/guide/references/note.md').read_text())
        self.assertEqual(b'Read references/note.md',self.call('skill','show','sample-guide/guide'))
        discover = ('plugin', 'discover-skills')
        self.assertIn(b'jeeves skill show sample-guide/guide', self.call(*discover))
        self.call('plugin', 'disable', 'sample-guide', '--scope', 'local')
        self.assertNotIn(b'sample-guide', self.call(*discover))
        self.call('plugin', 'uninstall', 'sample-guide', '--scope', 'local')
        self.assertIn(b'sample-guide/guide', self.call(*discover))
        for layer in ('project', 'user'):
            self.call('plugin', 'uninstall', 'sample-guide', '--scope', layer)
        self.assertNotIn(b'sample-guide', self.call(*discover))

    def test_portable_sidecar_commands(self):
        shared=self.pkg/'.claude-plugin/plugin.json'
        shared.parent.mkdir()
        shared.write_text(json.dumps(dict(name='sample-inventory',version='1.0.0',description='Manual inventory')))
        side=self.pkg/'.jeeves-plugin/plugin.json'
        side.parent.mkdir()
        original=json.loads(self.manifest.read_text())
        self.manifest.unlink()
        api=dict(api=2,commands=original['commands'])
        side.write_text(json.dumps(api))
        self.assertIn(b'entry',self.call('plugin','validate',self.pkg,code=1))
        api['entry']=original['entry']
        side.write_text(json.dumps(dict(api,name='sample_inventory')))
        self.assertIn(b'conflicting names',self.call('plugin','validate',self.pkg,code=1))
        side.write_text(json.dumps(api))
        self.entry.write_text('#!/bin/sh\nprintf "%s:%s" "$JEEVES_PLUGIN_ID" "$JEEVES_PLUGIN_API"\n')
        self.approve('plugin','link',self.pkg)
        self.assertEqual(b'sample-inventory:2',self.call('plugin','run','sample-inventory','inventory'))

    def test_install_tar_directory_contents(self):
        archive = self.home / 'package.tar.gz'
        subprocess.run(['tar', '-czf', archive, '-C', self.pkg, '.'], check=True)
        pin = hashlib.sha256(archive.read_bytes()).hexdigest()
        self.approve('plugin', 'install', archive, '--sha256', pin)
        self.assertEqual(b'sample_inventory: inventory\n', self.call('plugin', 'run', self.id, 'inventory'))

    def snapshot_repo(self, root):
        def git(*args):
            return subprocess.check_output(['git', '-C', root, *args], stderr=subprocess.PIPE).strip().decode()
        git('init', '-q')
        git('config', 'user.name', 'Fixture')
        git('config', 'user.email', 'fixture@example.invalid')
        gh = self.home / 'gh'
        gh.write_text('''#!/bin/sh
set -eu
[ "$1 $2 $3" = "api --hostname github.com" ]
case "$4" in
  repos/example/*/commits/trunk) exec cat "$HOME/${4%/commits/trunk}/head.json";;
  repos/example/*/tarball/*) exec cat "$HOME/$4";;
  repos/example/*) exec cat "$HOME/$4/repo.json";;
  *) exit 1;;
esac
''')
        gh.chmod(0o700)
        self.env.update(GH_TOKEN='fixture', PATH=f"{self.home}:/usr/bin:/bin")
        def publish():
            git('add', '.')
            git('commit', '-qm', 'fixture')
            sha = git('rev-parse', 'HEAD')
            transport = self.home / 'repos/example' / root.name
            (transport / 'tarball').mkdir(parents=True, exist_ok=True)
            (transport / 'repo.json').write_text(json.dumps(dict(default_branch='trunk')))
            (transport / 'head.json').write_text(json.dumps(dict(sha=sha)))
            git('archive', '--prefix=repo-snapshot/', '--format=tar.gz',
                '-o', str(transport / 'tarball' / sha), sha)
            return sha
        return publish

    def test_snapshot_same_version_update(self):
        publish = self.snapshot_repo(self.pkg)
        first = publish()
        install = ('plugin','install','https://github.com/example/fixture.git','--json')
        old = json.loads(self.approve(*install))
        self.assertEqual(first,old['commit'])
        (self.pkg/'notes.md').write_text('changed')
        second = publish()
        (self.home/'repos/example/fixture/repo.json').write_text(json.dumps(dict(default_branch='changed-default')))
        self.assertEqual('trunk',old['tracking_ref'])
        update = ('plugin','update',self.id)
        self.assertIn(b'controlling terminal',self.call(*update, code=1))
        self.approve(*update,answer=b'no\n',code=1)
        self.assertEqual(old,json.loads(self.call('plugin','status',self.id,'--json'))['receipt'])
        new = json.loads(self.approve(*update,'--json'))
        self.assertEqual((second,old['version']),(new['commit'],new['version']))
        (self.home/'repos/example/fixture/tarball'/second).unlink()
        self.assertEqual(new,json.loads(self.call(*update,'--json')))

    def test_snapshot_rejects_unsafe_members_before_consent(self):
        sha = self.snapshot_repo(self.pkg)()
        tarball = self.home/'repos/example/fixture/tarball'/sha
        for names,kind,count in ((['../out'],tarfile.REGTYPE,1),
                                 (['link'],tarfile.SYMTYPE,1),
                                 (['a','A'],tarfile.REGTYPE,1),
                                 ([],tarfile.REGTYPE,4097)):
            with self.subTest(names=names,count=count):
                with tarfile.open(tarball,'w:gz') as tar:
                    tar.add(self.manifest,arcname='wrapper/plugin.json')
                    for path in (names or map(str,range(count))):
                        member = tarfile.TarInfo('wrapper/'+path)
                        member.type=kind
                        if kind==tarfile.SYMTYPE:
                            member.linkname='../outside'
                        tar.addfile(member)
                error=self.call('plugin','install','example/fixture',code=1)
                self.assertNotIn(b'controlling terminal',error)
                self.assertEqual([],json.loads(self.call('plugin','list','--json')))

    def test_catalog_rejects_unsafe_sources(self):
        root = self.home/'catalog'
        manifest = root/'.claude-plugin/marketplace.json'
        manifest.parent.mkdir(parents=True)
        for src in ('./../outside','/absolute',{'source':'command','command':'setup'},
                    {'source':'url','url':'https://github.com/example/tools','headersHelper':'setup'}):
            with self.subTest(source=src):
                manifest.write_text(json.dumps(dict(name='examples',owner={'name':'Example'},
                                      plugins=[dict(name='guide',source=src)])))
                self.call('plugin','validate',root,code=1)
                self.call('plugin','marketplace','add',root,code=1)
                self.assertEqual([],json.loads(self.call('plugin','marketplace','list','--json')))

    def test_marketplace_is_discovery_not_authority(self):
        root = self.home/'catalog'
        manifest = root/'.claude-plugin/marketplace.json'
        manifest.parent.mkdir(parents=True)
        catalog = dict(name='examples',owner={'name':'Example'},plugins=[])
        for name in ('guide-one','guide_two'):
            pkg = root/name
            (pkg/'.claude-plugin').mkdir(parents=True)
            (pkg/'.claude-plugin/plugin.json').write_text(json.dumps(dict(name=name,version='1.0.0',description=name)))
            skill = pkg/'skills/guide/SKILL.md'
            skill.parent.mkdir(parents=True)
            skill.write_text(name)
            catalog['plugins'].append(dict(name=name,source='./'+name))
        (root/'guide_two/.claude-plugin/plugin.json').unlink()
        catalog['plugins'][1].update(strict=False,version='1.0.0',description='second guide')
        manifest.write_text(json.dumps(catalog))
        publish = self.snapshot_repo(root)
        first = publish()
        error = self.call('plugin','install','example/catalog',code=1)
        for cmd in ('marketplace add example/catalog','install guide-one@examples','install guide_two@examples'):
            self.assertIn(cmd.encode(),error)
        self.assertEqual([],json.loads(self.call('plugin','list','--json')))
        market = ('plugin','marketplace')
        self.call(*market,'add','example/catalog')
        self.assertIn(b'guide-one@examples',self.call('plugin','list','--available'))
        rc = json.loads(self.approve('plugin','install','guide-one@examples','--json'))
        self.assertEqual((first,'guide-one'),(rc['commit'],rc['subdir']))
        external = self.home/'external'
        shutil.copytree(root/'guide-one',external)
        meta = external/'.claude-plugin/plugin.json'
        meta.write_text(json.dumps(dict(name='external',version='1.0.0',description='External guide')))
        external_sha = self.snapshot_repo(external)()
        catalog['plugins'].append(dict(name='external',source=dict(source='github',repo='example/external')))
        catalog['plugins'][0]['source']=dict(source='github',repo='example/elsewhere')
        manifest.write_text(json.dumps(catalog))
        publish()
        self.call(*market,'update','examples')
        external_rc=json.loads(self.approve('plugin','install','external@examples','--json'))
        self.assertEqual(('example/external',external_sha),(external_rc['source'],external_rc['commit']))
        self.assertIn(b'changed origin',self.call('plugin','update','guide-one',code=1))
        self.call(*market,'remove','examples')
        self.assertIn(b'restore marketplace',self.call('plugin','update','guide-one',code=1))
        self.assertEqual(b'guide-one',self.call('skill','show','guide-one/guide'))
        self.call(*market,'add',manifest)
        (root/'guide_two/skills/guide/SKILL.md').write_text('changed since registration')
        self.approve('plugin','install','guide_two@examples')
        self.assertEqual(b'guide_two',self.call('skill','show','guide_two/guide'))

    def test_scopes_keep_distinct_snapshot_selections(self):
        publish = self.snapshot_repo(self.pkg)
        first = publish()
        def install(scope):
            return json.loads(self.approve('plugin','install','example/fixture','--scope',scope,'--json'))
        user = install('user')
        (self.pkg/'notes.md').write_text('project revision')
        second = publish()
        project = install('project')
        def status():
            return json.loads(self.call('plugin','status',self.id,'--json'))['receipt']
        self.assertEqual((second,'project'),(status()['commit'],status()['scope']))
        (self.pkg/'notes.md').write_text('another project revision')
        third=publish()
        project=json.loads(self.approve('plugin','update',self.id,'--scope','project','--json'))
        self.assertEqual(third,project['commit'])
        self.assertEqual(first,json.loads(self.call('plugin','status',self.id,'--scope','user','--json'))['receipt']['commit'])
        self.call('plugin','disable',self.id,'--scope','local')
        self.assertFalse(status()['session_enabled'])
        self.assertEqual(('local','project'),(status()['session_scope'],status()['scope']))
        self.assertEqual([],json.loads(self.call('plugin','list','--scope','local','--json')))
        self.call('plugin','uninstall',self.id,'--scope','local')
        self.assertTrue(status()['session_enabled'])
        stale = time.time() - 40*86400
        for rc in (user,project):
            os.utime(rc['root'], (stale,stale))
        self.call('plugin','gc')
        self.assertTrue(Path(user['root']).is_dir())
        self.call('plugin','uninstall',self.id,'--scope','project')
        self.assertEqual((first,'user'),(status()['commit'],status()['scope']))

    def test_explicit_release_checksum_failure(self):
        archive, _, digest = self.archive('1.0.0')
        repo = 'example/tools'
        tag = f'{self.id}-v1.0.0'
        asset = github_release(self.home, self.env, repo, tag, archive, platform="any")
        rc = json.loads(self.approve('plugin', 'install', f'{repo}@{tag}', '--json'))
        self.assertEqual((f'{repo}@{tag}', digest), (rc['source'], rc['digest']))
        self.assertEqual(rc,json.loads(self.call('plugin','update',self.id,'--json')))
        asset.write_bytes(b'damaged')
        self.assertIn(b'SHA256SUMS', self.call('plugin', 'upgrade', self.id, rc['source'], code=1))
        self.assertEqual(rc, json.loads(self.call('plugin', 'info', self.id, '--json'))['receipt'])

    def test_gc_keeps_busy_and_referenced_trees_across_instances(self):
        selected = self.home/'instance'
        (selected/'config').mkdir(parents=True)
        state = self.home/'state'
        (selected/'config/jeeves.json').write_text(json.dumps(dict(state_dir=str(state))))
        args = ('--home', selected, 'plugin', 'gc', '--json')
        first = self.archive('1.0.0')[0]
        old = Path(json.loads(self.approve('plugin', 'install', first, '--json'))['root'])
        first.write_bytes(self.archive('1.1.0')[0].read_bytes())
        active = Path(json.loads(self.approve('plugin', 'upgrade', self.id, first, '--json'))['root'])
        registry = active.parent.parent
        stage = registry/('.stage-' + 'a'*32)
        stage.mkdir(mode=0o700)
        garbage = active.parent/('b'*64)
        shutil.copytree(old, garbage)
        stale = time.time() - 40*86400
        def age(path):
            os.utime(path, (stale, stale))
        for p in (old, active, stage, garbage):
            age(p)
        def record(home, phase):
            key = hashlib.sha256(os.fsencode(home)).hexdigest()
            base = self.home/'.local/state/jeeves/instances'/key/'plugin-jobs'/self.id
            for path in reversed([base, *base.parents]):
                if not path.exists():
                    path.mkdir(mode=0o700)
            (base/'runs').mkdir(mode=0o700)
            (base/'jobs').mkdir(mode=0o700)
            p = base/'runs'/(key + '.json')
            p.write_text(json.dumps(dict(api=1, id=self.id, digest=old.name, run_key=key,
                                         phase=phase, bead='job-1', worker_id='worker')))
            p.chmod(0o600)
            age(p)
            return p
        elsewhere = record(self.home/'other-instance', 'unknown')
        closed = record(selected, 'closed')
        snap = state/'plugins'/self.id/('.jeeves-tick-' + 'c'*32)
        (snap/'receipts').mkdir(parents=True, mode=0o500)
        for path in (snap, snap.parent, snap.parent.parent, state):
            path.chmod(0o700)
        age(snap)
        stage_fd = os.open(stage, os.O_RDONLY)
        try:
            fcntl.flock(stage_fd, fcntl.LOCK_EX)
            counts = json.loads(self.call(*args))
            self.assertEqual(dict(trees=1, stages=0, receipts=1, snapshots=1), counts)
        finally:
            os.close(stage_fd)
        for path in (old, active, elsewhere, stage):
            self.assertTrue(path.exists(), path)
        for path in (garbage, closed, snap):
            self.assertFalse(path.exists(), path)
        elsewhere.write_text('broken')
        self.call(*args, code=1)
        self.assertTrue(old.exists())
        elsewhere.unlink()
        self.call(*args)
        self.assertFalse(stage.exists())
        self.assertFalse(old.exists())
        self.assertTrue(active.exists())

    def test_immutable_upgrade_and_rollback(self):
        first = self.archive('1.0.0')
        second = self.archive('1.1.0')
        install = ('plugin', 'install', first[0], '--json')
        self.assertIn(b'controlling terminal', self.call('plugin', 'install', first[0], code=1))
        rc = json.loads(self.approve(*install, answer=b'y\n'))
        self.assertEqual(first[2], rc['digest'])
        old_tree = Path(rc['root'])
        self.assertEqual(0o700, (old_tree/'bin/inventory').stat().st_mode & 0o7777)
        self.assertIn(b'origin', self.call('plugin', 'upgrade', self.id, second[0], code=1))
        original = first[0].read_bytes()
        first[0].write_bytes(second[0].read_bytes())
        upgrade = ('plugin', 'upgrade', self.id, first[0], '--json')
        self.approve(*upgrade, answer=b'no\n', code=1)
        self.assertEqual(rc, json.loads(self.call('plugin', 'info', self.id, '--json'))['receipt'])
        self.call('plugin', 'upgrade', self.id, first[0], '--sha256', first[2], code=1)
        self.assertEqual(first[2], json.loads(self.approve(*upgrade))['previous_digest'])
        self.assertTrue(old_tree.is_dir())
        self.call('plugin', 'upgrade', self.id, *first, code=1)
        self.approve('plugin', 'remove', self.id)
        first[0].write_bytes(original)
        self.assertEqual(rc['digest'], json.loads(self.approve(*install))['digest'])

    def test_background_switch_follows_home_and_effects(self):
        home = self.home / 'instance'
        (home / 'config').mkdir(parents=True)
        (home / 'config/jeeves.json').write_text(json.dumps(dict(state_dir=str(self.home/'state'))))
        clone = self.home / 'clone'
        shutil.copytree(home, clone)
        def enabled(selected=home):
            return json.loads(self.call('--home', selected, 'plugin', 'info', self.id, '--json'))['enabled']
        enable = ('--home', home, 'plugin', 'schedule', 'enable', self.id)
        self.assertIn(b'plugin schedule enable', self.call('--home', home, 'plugin', 'enable', self.id, code=2))
        manifest = json.loads(self.manifest.read_text())
        manifest.update(prompts=[dict(name='review', file='review.md')], hooks=[dict(name='watch.tick', effects=[])])
        self.manifest.write_text(json.dumps(manifest))
        (self.pkg/'review.md').write_text('Review')
        self.approve('plugin', 'link', self.pkg)
        self.assertIn(b'mutable', self.call(*enable, code=1))
        self.call('plugin', 'remove', self.id)
        def publish(version):
            src, _, _ = self.archive(version, [('review.md', tarfile.REGTYPE, b'Review')])
            return src.replace(self.home / 'release.tar.gz')
        archive = publish('1.0.0')
        self.approve('plugin', 'install', archive)
        self.assertFalse(enabled())
        self.call(*enable)
        self.assertTrue(enabled())
        self.assertFalse(enabled(clone))
        self.call('plugin', 'disable', self.id)
        self.assertTrue(enabled())
        self.approve('plugin', 'upgrade', self.id, publish('1.1.0'))
        self.assertTrue(enabled())
        manifest['hooks'][0]['effects'] = ['worker.request']
        self.manifest.write_text(json.dumps(manifest))
        self.approve('plugin', 'upgrade', self.id, publish('1.2.0'))
        self.assertFalse(enabled())
        self.call(*enable)
        self.call('plugin', 'remove', self.id)
        self.approve('plugin', 'install', archive)
        self.assertFalse(enabled())

    def test_watch_isolates_ticks_and_persists_backoff(self):
        instance, state = self.home / 'instance', self.home / 'state'
        (instance / 'config').mkdir(parents=True)
        br = self.home / 'br'
        br.write_text('''#!/bin/sh
if [ "$1" = ready ] && [ -f "$HOME/slow.calls" ]; then echo '[{"id":"ready-1","title":"ready"}]'
elif [ "$4" = --deferred ] && [ -f "$HOME/unavailable" ]; then exit 1
else echo '[]'; fi
''')
        br.chmod(0o700)
        (instance / 'config/jeeves.json').write_text(json.dumps(dict(
            state_dir=str(state), repositories=dict(root='repo'), terminal=dict(backend='rex'), tools=dict(br=str(br)))))
        cli = ('--home', instance)
        watch = (*cli, 'watch', '--checks', '1')
        base = json.loads(self.manifest.read_text())
        self.entry.write_text('''#!/bin/sh
cat >/dev/null
echo run >> "$HOME/$JEEVES_PLUGIN_ID.calls"
case "$JEEVES_PLUGIN_ID" in
slow) sleep 90 & echo $! > "$HOME/slow.pid"; wait;;
crash) kill -TERM $$;;
invalid) echo bad; exit;;
large) head -c 16385 /dev/zero; exit;;
esac
echo '{"api":1,"status":"idle"}'
''')
        def switch(op, name):
            return (*cli, 'plugin', 'schedule', op, name)

        enabled = ('slow', 'crash', 'invalid', 'large', 'healthy')
        for name in (*enabled, 'disabled', 'unapproved', 'no_hook', 'linked'):
            hooks = [] if name == 'no_hook' else [dict(name='watch.tick', effects=[])]
            commands = [dict(name='check', role='main', home='required', mode='watch.tick')] if name == 'slow' else base['commands']
            self.manifest.write_text(json.dumps(dict(base, id=name, hooks=hooks, commands=commands)))
            if name == 'linked':
                self.approve('plugin', 'link', self.pkg)
                continue
            scope='project' if name=='healthy' else 'user'
            self.approve('plugin', 'install', *self.archive('1.0.0'), '--scope',scope)
            if name in (*enabled, 'disabled'):
                self.call(*switch('enable', name))
        self.call('plugin','disable','healthy','--scope','local')
        self.call(*switch('disable', 'disabled'))
        self.assertIn(b'undeclared watch.tick', self.call(*switch('enable', 'no_hook'), code=1))
        for k in ('JEEVES_DEPUTY', 'JEEVES_WORKER_NAME'):
            self.env[k] = 'fixture'
            self.assertIn(b'main operator', self.call(*switch('disable', 'healthy'), code=1))
            if k == 'JEEVES_DEPUTY':
                (state / 'deputies/fixture').mkdir(parents=True)
                self.call(*watch)
            del self.env[k]
        self.assertFalse(list(self.home.glob('*.calls')))

        self.env["JEEVES_TEST_TICK_SECONDS"] = "2"
        with subprocess.Popen([BIN, *map(str, (*cli, 'watch', '--checks', '5', '--interval', '0.4'))],
                              env=self.env, cwd=instance) as p:
            try:
                deadline = time.monotonic() + 8
                while time.monotonic() < deadline:
                    if (state / 'heartbeat.json').exists() and json.loads((state / 'heartbeat.json').read_text())['ready'] == 1:
                        break
                    time.sleep(.05)
                self.assertEqual(1, json.loads((state / 'heartbeat.json').read_text())['ready'])
                self.assertIn('ready-1', (state / 'events.jsonl').read_text())
                self.assertIsNone(p.poll())  # Slow tick still pending, yet task checks progressed.
                self.assertIn(b'busy', self.call(*cli, 'plugin', 'run', 'slow', 'check', code=1))
                self.assertEqual(0, p.wait(timeout=8))
                with self.assertRaises(ProcessLookupError):
                    os.kill(int((self.home / "slow.pid").read_text()), 0)
            finally:
                if p.poll() is None:
                    p.kill()
        def history(name):
            return json.loads(self.call(*cli, 'plugin', 'info', name, '--json'))['last_tick']

        for name in ('slow', 'crash', 'invalid', 'large'):
            self.assertEqual(['run'], (self.home / (name + '.calls')).read_text().splitlines())
            last = history(name)
            self.assertEqual(('failed', 1), (last['status'], last['failures']))
        events = [json.loads(line) for line in (state / 'events.jsonl').read_text().splitlines()]
        failures = [e for e in events if e.get('event') == 'plugin-tick-failed']
        self.assertCountEqual(['slow', 'crash', 'large', 'invalid'], [e['id'] for e in failures])
        why = history('crash')['reason']
        for command in [('plugin', 'info', 'crash'), ('doctor',)]:
            process = subprocess.run([BIN, *map(str, (*cli, *command))], env=self.env,
                                     cwd=self.home, capture_output=True, timeout=10)
            report = process.stdout.decode()
            self.assertIn('crash 1.0.0 enabled', report)
            self.assertIn('last_tick: failed', report)
            self.assertIn(why, report)
        self.assertEqual('idle', history('healthy')['status'])
        self.assertGreater(len((self.home / 'healthy.calls').read_text().splitlines()), 1)
        self.assertEqual(set(enabled), {p.stem for p in self.home.glob('*.calls')})
        # Third-party hooks do not consult the learning ledger.
        (self.home / 'unavailable').touch()
        self.call(*watch)
        self.assertEqual('idle', history('healthy')['status'])

    def test_registry_boundaries(self):
        self.approve('plugin', 'link', self.pkg)
        root = self.home/'.local/share/jeeves/plugins'
        root.chmod(0o777)
        self.assertIn(b'writable by others', self.call('plugin', 'info', self.id, code=1))
        root.chmod(0o700)
        receipts = root/'.receipts'
        moved = receipts.rename(root/'elsewhere')
        receipts.symlink_to(moved, target_is_directory=True)
        self.call('plugin', 'info', self.id, code=1)
        receipts.unlink()
        moved.rename(receipts)
        home = self.home/'instance'
        (home/'config').mkdir(parents=True)
        (home/'config/jeeves.json').write_text(json.dumps(dict(state_dir=str(self.home/'state'), repositories=dict(root=str(self.home)))))
        self.assertIn(b'overlaps', self.call('--home', home, 'plugin', 'list', code=1))
        for marker in ('JEEVES_HOST', 'JEEVES_FORWARDED'):
            self.env[marker] = '1'
            for help_arg in ('-h', '--help', 'help'):
                self.assertIn(b'Usage: jeeves plugin', self.call('plugin', help_arg))
            for args in [('list',), ('info', self.id), ('run', self.id, 'inventory'), ('install', self.pkg)]:
                self.assertIn(b'local invocation', self.call('plugin', *args, code=1))
            del self.env[marker]

    def test_archive_limits(self):
        args = self.archive('1.0.0', [(f'files/{n}', tarfile.REGTYPE, b'') for n in range(4097)])
        self.assertIn(b'entry limit', self.call('plugin', 'install', *args, code=1))
        with args[0].open('wb') as f:
            f.truncate(64 * 1024 * 1024 + 1)
        self.assertIn(b'size limit', self.call('plugin', 'install', *args, code=1))
        self.assertEqual([], json.loads(self.call('plugin', 'list', '--json')))

    def test_rejected_archives_do_not_register(self):
        for path, kind in [('bin/Inventory', tarfile.REGTYPE), ('BIN/a', tarfile.REGTYPE), ('bin/inventory', tarfile.REGTYPE), ('bin/inventory/x', tarfile.REGTYPE), ('../outside', tarfile.REGTYPE), ('/absolute', tarfile.REGTYPE), ('link', tarfile.LNKTYPE), ('symlink', tarfile.SYMTYPE), ('pipe', tarfile.FIFOTYPE)]:
            with self.subTest(path=path):
                source = self.archive('1.0.0', [(path, kind, b'')])
                err = self.call('plugin', 'install', *source, code=1)
                self.assertNotIn(b'controlling terminal', err)
                if kind in (tarfile.REGTYPE, tarfile.SYMTYPE):
                    self.assertIn(path.encode(), err)
                self.assertEqual([], json.loads(self.call('plugin', 'list', '--json')))

    def test_bad_manifest_before_confirmation(self):
        original = self.manifest.read_text()
        for change in ({'id': '-bad'}, {'entry': '../run'}, {'version': '01.2.3'}, {'extra': 1}, {'prompts': None}, {'api': '1'}, {'description': '\u001b'}, {'description': [65]}, {'commands': [{'name': 'tick', 'role': 'main', 'home': 'required', 'mode': 'watch.tick'}]}, {'skills': [{'name': 'x', 'file': 'a'}] * 2}):
            with self.subTest(change=change):
                self.manifest.write_text(json.dumps(dict(json.loads(original), **change)))
                self.assertIn(next(iter(change)).encode(), self.call('plugin', 'link', self.pkg, code=1))
        for raw in (original.encode()+b'{}', b'\xff', original.encode()+b' '*(64*1024)):
            self.manifest.write_bytes(raw)
            self.assertIn(b'plugin.json', self.call('plugin', 'link', self.pkg, code=1))
        self.manifest.write_text('{"api":1,' + original[1:])
        self.assertIn(b'plugin.json', self.call('plugin', 'link', self.pkg, code=1))
        self.manifest.write_text(original)
        self.entry.unlink()
        self.entry.symlink_to('/bin/sh')
        self.assertIn(b'entry', self.call('plugin', 'link', self.pkg, code=1))


if __name__ == '__main__':
    unittest.main()
