#!/usr/bin/env node
// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
// Scenes stay local. The browser fetches
// Excalidraw 0.18.0, React 18.3.1 and fonts from esm.sh for rendering only.
import { spawn } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const files = process.argv.slice(2);
if (!files.length || files.some(f => !f.endsWith('.excalidraw'))) {
  throw new Error('usage: render_excalidraw.mjs FILE.excalidraw…');
}
const browser = [
  '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
  '/Applications/Brave Browser.app/Contents/MacOS/Brave Browser',
  '/Applications/Chromium.app/Contents/MacOS/Chromium',
].find(existsSync);
if (!browser) throw new Error('Install no tools automatically. Ask for an available Chromium browser.');
const scratch = resolve(dirname(fileURLToPath(import.meta.url)), '../../../.agents/plans/pwfw43-architecture/render');
mkdirSync(scratch, { recursive: true });
const work = mkdtempSync(join(scratch, 'jeeves-diagrams-'));
const chrome = spawn(browser, ['--headless=new', '--disable-gpu', '--no-first-run', '--disable-background-networking', '--remote-debugging-port=0',
  '--remote-debugging-address=127.0.0.1', `--user-data-dir=${join(work, 'profile')}`, 'about:blank'], { stdio: 'ignore' });
const sleep = ms => new Promise(r => setTimeout(r, ms));
const page = scene => `<!doctype html><meta charset=utf-8>
<style>html,body{margin:0;background:#fff}</style><div id=o></div>
<script type="importmap">{"imports":{"react":"https://esm.sh/react@18.3.1","react/jsx-runtime":"https://esm.sh/react@18.3.1/jsx-runtime","react-dom":"https://esm.sh/react-dom@18.3.1","react-dom/client":"https://esm.sh/react-dom@18.3.1/client"}}</script>
<script type=module>
try {
  const m = await import('https://esm.sh/@excalidraw/excalidraw@0.18.0?external=react,react-dom');
  const scene = ${scene.replaceAll('<', '\\u003c')};
  const svg = await m.exportToSvg({ elements: scene.elements, files: scene.files || {},
    appState: { ...scene.appState, exportBackground: true, exportPadding: 20 } });
  document.getElementById('o').appendChild(svg);
  await document.fonts.ready;
  document.title = 'OK ' + svg.getAttribute('width') + 'x' + svg.getAttribute('height');
} catch (e) { document.title = 'ERR ' + e; }
</script>`;
let sock;
try {
  let port;
  for (let i = 0; i < 100 && !port; i++) {
    if (chrome.exitCode !== null) throw new Error('Headless browser exited before startup');
    try { port = Number(readFileSync(join(work, 'profile/DevToolsActivePort'), 'utf8').split('\n')[0]); } catch {}
    await sleep(100);
  }
  if (!port) throw new Error('Headless browser startup timed out');
  const targets = await (await fetch(`http://127.0.0.1:${port}/json/list`)).json();
  const endpoint = targets.find(t => t.type === 'page')?.webSocketDebuggerUrl;
  if (!endpoint) throw new Error('No disposable browser page');
  sock = new WebSocket(endpoint);
  await new Promise((resolve, reject) => { sock.onopen = resolve; sock.onerror = reject; });
  let seq = 0;
  const pending = new Map();
  sock.onmessage = e => {
    const m = JSON.parse(e.data);
    if (!pending.has(m.id)) return;
    const { resolve, reject, timer } = pending.get(m.id);
    clearTimeout(timer);
    pending.delete(m.id);
    if (m.error) reject(new Error(JSON.stringify(m.error))); else resolve(m);
  };
  const send = (method, params = {}) => new Promise((resolve, reject) => {
    const id = ++seq;
    const timer = setTimeout(() => { pending.delete(id); reject(new Error(`${method} timed out`)); }, 15000);
    pending.set(id, { resolve, reject, timer });
    sock.send(JSON.stringify({ id, method, params }));
  });
  await send('Page.enable');
  for (const file of files) {
    const scene = readFileSync(file, 'utf8');
    JSON.parse(scene);
    const html = join(work, 'page.html');
    writeFileSync(html, page(scene));
    let title = '';
    for (let attempt = 0; attempt < 3 && !title.startsWith('OK'); attempt++) {
      title = '';
      await send('Page.navigate', { url: pathToFileURL(html).href });
      for (let i = 0; i < 120 && !/^(OK|ERR)/.test(title); i++) {
        await sleep(500);
        title = (await send('Runtime.evaluate', { expression: 'document.title' })).result?.result?.value || '';
      }
    }
    if (!title.startsWith('OK')) throw new Error(`${file}: ${title || 'render timed out'}`);
    const [width, height] = title.slice(3).split('x').map(n => Math.ceil(Number(n)));
    await send('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: 1, mobile: false });
    await sleep(300);
    const shot = await send('Page.captureScreenshot', { format: 'png', clip: { x: 0, y: 0, width, height, scale: 1 }, captureBeyondViewport: true });
    const out = resolve(file).replace(/\.excalidraw$/, '.png');
    writeFileSync(out, Buffer.from(shot.result.data, 'base64'));
    console.log(`${file.replace(/\.excalidraw$/, '.png')} ${width}x${height}`);
  }
} finally {
  sock?.close();
  chrome.kill();
  // Retain disposable files for diagnosis. Never use or alter the user's profile.
}
