// Saves design/maply.fig by closing and reopening it, then checks the file on disk changed.
// A plain save_document can leave OpenPencil thinking the file "changed on disk", after which it
// holds every write until someone clicks Reload. Reopening resets that.
// Usage: node design/tools/save.mjs   (run from the repo root, with nothing else writing)
import { spawn } from 'node:child_process';
import { statSync } from 'node:fs';
import { resolve } from 'node:path';
import { closeBridge, holdLock } from './session.mjs';

holdLock('save.mjs');

const FILE = resolve(process.env.OP_FILE ?? 'design/maply.fig');
const bin =
  process.env.OPENPENCIL_MCP_BIN ?? 'openpencil-mcp';
const p = spawn(bin, [], {
  stdio: ['pipe', 'pipe', 'ignore'],
  env: { ...process.env, OPENPENCIL_MCP_ROOT: process.cwd() },
});
let buf = '';
const waiters = new Map();
let id = 0;
p.stdout.on('data', d => {
  buf += d;
  let i;
  while ((i = buf.indexOf('\n')) >= 0) {
    const line = buf.slice(0, i);
    buf = buf.slice(i + 1);
    if (!line.trim()) continue;
    const m = JSON.parse(line);
    if (m.id != null && waiters.has(m.id)) {
      waiters.get(m.id)(m);
      waiters.delete(m.id);
    }
  }
});
const req = (method, params) =>
  new Promise(r => {
    const n = ++id;
    waiters.set(n, r);
    p.stdin.write(JSON.stringify({ jsonrpc: '2.0', id: n, method, params }) + '\n');
  });
const sleep = ms => new Promise(r => setTimeout(r, ms));
const call = async (name, args) => {
  const r = await req('tools/call', { name, arguments: args });
  const t = r.result?.content?.[0]?.text ?? JSON.stringify(r.error);
  if (r.result?.isError) throw new Error(`${name}: ${t}`);
  try {
    return JSON.parse(t);
  } catch {
    return t;
  }
};
await req('initialize', {
  protocolVersion: '2025-06-18',
  capabilities: {},
  clientInfo: { name: 'save', version: '1' },
});
p.stdin.write(JSON.stringify({ jsonrpc: '2.0', method: 'notifications/initialized' }) + '\n');

const before = statSync(FILE).mtimeMs;
const doc = (await call('list_documents', {})).documents.find(d => d.path === FILE);
if (!doc) {
  console.log('maply.fig is not open; opening it');
  // A big file can outlast the 20s RPC limit: keep checking for the tab
  await call('open_document', { path: FILE }).catch(e => {
    if (!/timeout/i.test(e.message)) throw e;
  });
  let tab;
  for (let i = 0; i < 30 && !tab; i++) {
    tab = (await call('list_documents', {}).catch(() => ({ documents: [] }))).documents.find(
      d => d.path === FILE
    );
    if (!tab) await sleep(2000);
  }
  console.log(tab ? `opened as ${tab.id}` : 'NOT opened');
  await closeBridge(p);
  process.exit(tab ? 0 : 1);
}

// Save in place first and confirm the file on disk changed. Only then close and reopen: closing
// a document whose save didn't land would reopen the older file and lose the work since.
// A big file can take longer than the 20s RPC limit to write, so keep checking the disk.
try {
  await call('save_document', { document_id: doc.id, path: FILE });
} catch (e) {
  if (!/timeout/i.test(e.message)) throw e;
}
let saved = false;
for (let i = 0; i < 45 && !saved; i++) {
  saved = statSync(FILE).mtimeMs > before;
  if (!saved) await sleep(2000);
}
if (!saved) {
  console.log('NOT SAVED: the file on disk did not change. Left the document open; nothing was closed.');
  await closeBridge(p);
  process.exit(1);
}
// Saved: closing now has nothing to lose, and reopening resets OpenPencil's view of the file
try {
  await call('close_document', { document_id: doc.id, unsaved: 'save' });
} catch (e) {
  if (!/timeout/i.test(e.message)) throw e;
}
// Wait for the tab to close before reopening, so the reopened copy is the saved file
for (let i = 0; i < 15; i++) {
  const open = (await call('list_documents', {})).documents.some(d => d.path === FILE);
  if (!open) break;
  await sleep(2000);
}
// Opening a big file can outlast the 20s RPC limit too: keep checking for the tab
try {
  await call('open_document', { path: FILE });
} catch (e) {
  if (!/timeout/i.test(e.message)) throw e;
}
let reopened;
for (let i = 0; i < 30 && !reopened; i++) {
  reopened = (await call('list_documents', {}).catch(() => ({ documents: [] }))).documents.find(
    d => d.path === FILE
  );
  if (!reopened) await sleep(2000);
}
console.log(
  saved
    ? `saved ${new Date(statSync(FILE).mtimeMs).toLocaleTimeString()}`
    : 'NOT SAVED: the file on disk did not change',
  reopened ? `, reopened as ${reopened.id}` : ', NOT reopened'
);
await closeBridge(p);
process.exit(saved && reopened ? 0 : 1);
