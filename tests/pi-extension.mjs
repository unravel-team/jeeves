// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
// Model-free Pi API boundary. Helpers, mailbox, tools and cursor are real.
import { createInterface } from 'node:readline';
import { pathToFileURL } from 'node:url';

const callbacks = new Map();
const tools = new Map();
const output = value => console.log(JSON.stringify(value));
const { default: load } = await import(pathToFileURL(process.env.JEEVES_PI_EXTENSION));
load({
  on: (event, callback) => callbacks.set(event, callback),
  registerTool: tool => { if (process.argv.length === 2 || process.argv.slice(2).includes(tool.name)) tools.set(tool.name, tool); },
  sendMessage: ({ content }, options) => output({ content, ...options }),
});
await callbacks.get('session_start')({}, { sessionManager: { getSessionFile: () => '/synthetic/pi.jsonl' } });
try {
  for await (const line of createInterface({ input: process.stdin })) {
    const { tool, params } = JSON.parse(line);
    const guard = callbacks.get('tool_call');
    const decision = await guard?.({ toolName: tool, input: params }, { cwd: process.cwd() });
    if (decision?.block) { output(decision); continue; }
    const result = await tools.get(tool).execute('call', params);
    output({ result: JSON.parse(result.content[0].text) });
  }
} finally {
  await callbacks.get('session_shutdown')();
}
