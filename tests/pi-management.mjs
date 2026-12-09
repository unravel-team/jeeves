// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { pathToFileURL } from 'node:url';
import { promisify } from 'node:util';

const [entry, binary] = process.argv.slice(2);
const adapter = (await import(pathToFileURL(entry))).default;
const commands = new Map(), events = new Map(), calls = [], messages = [];
const ctx = { cwd: process.cwd(), ui: { notify: msg => messages.push(msg) } };
adapter({registerCommand: (name, c) => commands.set(name, c), on: (name, f) => events.set(name, f),
  exec: async (file, args, {cwd}) => {
    calls.push([file, args, cwd]);
    const {stdout, stderr} = await promisify(execFile)(binary, args, {cwd});
    return {stdout, stderr, code: 0};
  },
});
delete process.env.JEEVES_HOME;
delete process.env.JEEVES_PI_HOME;
await events.get('session_start')({}, ctx);
assert.equal(calls.length, 0);
process.env.JEEVES_PI_HOME = ctx.cwd;
await events.get('session_start')({}, ctx);
assert.deepEqual(calls.pop(), ['jeeves', ['plugin', 'discover-skills'], ctx.cwd]);
const run = input => commands.get('jeeves:plugin').handler(input, ctx);
await run('');
assert.deepEqual(calls.pop(), ['jeeves', ['plugin'], ctx.cwd]);
assert.match(messages.pop(), /Default install scope: user/);
await run('validate "two words;$(false)"');
assert.deepEqual(calls.pop()[1], ['plugin', 'validate', 'two words;$(false)']);
await run('install "repo/a\'b"');
assert.equal(calls.length, 0);
assert.equal(messages.pop(), "Plugin not installed. Run in your terminal: jeeves plugin 'install' 'repo/a'\\''b'");
process.env.JEEVES_HOST = 'synthetic.invalid';
await run('list');
assert.match(messages.pop(), /plugin operations require local invocation/);
