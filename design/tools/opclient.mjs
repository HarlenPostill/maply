// OpenPencil MCP client for scripts: one connection per job, the lock, and helpers for the calls
// that kept going wrong (writes that time out but land, image fills, exports, gradients).
//   const op = await connect();
//   try { const page = await op.page('Proposals'); ... } finally { await op.close(); }
// `op.call(name, args, page)` names the document (doc.mjs) and the page on every call.
import { spawn } from 'node:child_process';
import { copyFileSync, mkdirSync, readFileSync, rmSync } from 'node:fs';
import { basename, dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { resolveDoc } from './doc.mjs';
import { closeBridge, holdLock } from './session.mjs';

const bin = process.env.OPENPENCIL_MCP_BIN ?? 'openpencil-mcp';
const sleep = ms => new Promise(r => setTimeout(r, ms));
const REPO = resolve(dirname(fileURLToPath(import.meta.url)), '../..');
// An XPath string literal (1.0 has no escapes: a name with ' goes in double quotes)
const xq = s => (s.includes("'") ? `"${s}"` : `'${s}'`);
const isTimeout = e => /timeout/i.test(e?.message ?? '');

/** Colour tokens for JSX: `defs` goes once at the top of a render, `c('green/default')` binds one. */
export function tokens(mode = 'Light') {
  const flat = (g, pre = '') =>
    Object.entries(g).flatMap(([k, v]) => (v.$value ? [[pre + k, v.$value]] : flat(v, `${pre}${k}/`)));
  const read = m => Object.fromEntries(flat(JSON.parse(readFileSync(`${REPO}/design/tokens/Color/${m}.tokens.json`, 'utf8'))));
  const L = read('Light');
  const D = read('Dark');
  return {
    L,
    D,
    hex: name => (mode === 'Dark' ? D : L)[name],
    // Light only: the file already has the Dark mode (switch with set_variable_mode). A render
    // that also calls defineMode makes the next set_image_fill close the document (0.17).
    defs: `const color = defineVars("Color", ${JSON.stringify(L)}, { mode: "Light" })\n`,
    c: name => `{color[${JSON.stringify(name)}]}`,
  };
}

export async function connect({ lock = true } = {}) {
  if (lock) holdLock(process.argv[1]?.split('/').pop() ?? 'opclient');
  // OPENPENCIL_MCP_ROOT stays the repo: another root breaks finding the open document.
  // Exports go through exportPng, which writes inside the repo and moves the file.
  const p = spawn(bin, [], { stdio: ['pipe', 'pipe', 'ignore'], env: { ...process.env, OPENPENCIL_MCP_ROOT: REPO } });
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
      if (m.id != null && waiters.has(m.id)) { waiters.get(m.id)(m); waiters.delete(m.id); }
    }
  });
  const req = (method, params) => new Promise(r => { const n = ++id; waiters.set(n, r); p.stdin.write(JSON.stringify({ jsonrpc: '2.0', id: n, method, params }) + '\n'); });
  await req('initialize', { protocolVersion: '2025-06-18', capabilities: {}, clientInfo: { name: 'opclient', version: '2' } });
  p.stdin.write(JSON.stringify({ jsonrpc: '2.0', method: 'notifications/initialized' }) + '\n');

  let DOC;
  const NO_DOC = new Set(['list_documents', 'open_document']);
  // Reads retry on timeouts; writes never do (see `write`)
  const READ = /^(get_|list_|find_|query_|describe|export_|analyze_|search_|lint$)/;
  const SAFE = new Set(['update_node', 'reparent_node', 'set_fill', 'set_text', 'set_image_fill']);
  const call = async (name, args = {}, page, attempt = 0) => {
    const a = NO_DOC.has(name) ? args : { ...(DOC ? { document_id: DOC } : {}), ...(page ? { page_id: page } : {}), ...args };
    const r = await req('tools/call', { name, arguments: a });
    const t = r.result?.content?.[0]?.text ?? JSON.stringify(r.error);
    if (r.result?.isError || r.error) {
      // The app closed the document (it does, unprompted): later calls can't succeed
      if (/Document \\?".*?\\?" not found|app is not connected|no document is open/i.test(t))
        throw new Error(`${name}: OpenPencil dropped the file, and anything unsaved with it. ` +
          'Run `bash design/tools/recover.sh`, then re-run: a script that builds by name (render, topLevel) carries on.');
      if (/timeout/i.test(t) && (READ.test(name) || SAFE.has(name)) && attempt < 4) {
        await sleep(4000);
        return call(name, args, page, attempt + 1);
      }
      throw new Error(`${name}: ${t}`);
    }
    try { return JSON.parse(t); } catch { return t; }
  };

  /** A write that may time out and still land: on a timeout, poll `landed()` (~60s) instead of
   *  retrying blind, which draws it twice. Returns the call's result or what `landed` found. */
  const write = async (name, args, page, landed) => {
    try {
      return await call(name, args, page);
    } catch (e) {
      if (!isTimeout(e) || !landed) throw e;
      for (let i = 0; i < 20; i++) {
        await sleep(3000);
        const hit = await landed().catch(() => null);
        if (hit) return hit;
      }
      throw new Error(`${e.message} (and it hadn't landed after 60s: check before retrying)`);
    }
  };

  const within = async (rootId, selector, page) =>
    (await call('query_nodes', { selector: `//*[@id=${xq(rootId)}]${selector}` }, page)).nodes ?? [];
  const named = async (name, page, rootId) =>
    (await call('query_nodes', { selector: `${rootId ? `//*[@id=${xq(rootId)}]` : ''}//*[@name=${xq(name)}]` }, page)).nodes ?? [];

  /** The page's id, creating it if missing (create_page often times out and lands later). */
  const page = async name => {
    const find = async () => ((await call('list_pages', {})).pages ?? []).find(pg => pg.name === name);
    const found = await find();
    if (found) return found.id;
    return (await write('create_page', { name }, undefined, find)).id;
  };

  /** Renders JSX (prefixed with the token defs). The root element needs a unique `name`, so a
   *  timed-out render can be found instead of drawn twice. */
  const render = async (pageId, jsx, { parent_id, x, y, replace_id, defs = true } = {}) => {
    const name = jsx.match(/^[^<]*<\w+[^>]*?\sname=\{?["']([^"']+)["']/)?.[1];
    const before = name ? new Set((await named(name, pageId, parent_id)).map(n => n.id)) : new Set();
    const body = (defs ? tokens().defs : '') + (/^\s*</.test(jsx) ? `return ${jsx}` : jsx);
    const landed = name ? async () => (await named(name, pageId, parent_id)).find(n => !before.has(n.id)) : null;
    return write('render', { jsx: body, ...(parent_id && { parent_id }), ...(x != null && { x }), ...(y != null && { y }), ...(replace_id && { replace_id }) }, pageId, landed);
  };

  /** Content by layer name under rootId (first match per name, in document order):
   *  images { layer: path | [paths] } (photos FILL, PNG icons FIT), gradients [[layer, fromToken,
   *  toToken]] top to bottom (JSX can't draw gradients: a CSS string renders black), texts. */
  const fill = async (rootId, pageId, { images = {}, gradients = [], texts = {} } = {}) => {
    const t = tokens();
    const col = tok => (tok.endsWith('@0') ? `${t.hex(tok.slice(0, -2)).slice(0, 7)}00` : (t.hex(tok) ?? tok));
    for (const [layer, v] of Object.entries(images)) {
      const nodes = await within(rootId, `//*[@name=${xq(layer)}]`, pageId);
      for (const [i, path] of [v].flat().entries())
        if (nodes[i]) await call('set_image_fill', { id: nodes[i].id, image_path: path, scale_mode: /\.png$/i.test(path) ? 'FIT' : 'FILL' }, pageId);
        else console.warn(`fill: no layer "${layer}" #${i}`);
    }
    for (const [layer, from, to] of gradients)
      for (const n of await within(rootId, `//*[@name=${xq(layer)}]`, pageId))
        await call('set_fill', { id: n.id, gradient: 'top-bottom', color: col(from), color_end: col(to) }, pageId);
    for (const [layer, v] of Object.entries(texts)) {
      const nodes = await within(rootId, `//TEXT[@name=${xq(layer)}]`, pageId);
      for (const [i, text] of [v].flat().entries()) if (nodes[i]) await call('set_text', { id: nodes[i].id, text }, pageId);
    }
  };

  /** PNG of a node, to any path (OpenPencil can only write inside the repo). */
  const exportPng = async (nodeId, out, pageId, { scale = 1, maxEdge } = {}) => {
    const tmp = `${REPO}/.op-tmp`;
    mkdirSync(tmp, { recursive: true });
    const inRepo = `${tmp}/${Date.now()}-${basename(out)}`;
    try {
      await call('export_image', { ids: [nodeId], path: inRepo, scale, ...(maxEdge && { maxEdge }) }, pageId);
      mkdirSync(dirname(resolve(out)), { recursive: true });
      copyFileSync(inRepo, resolve(out));
    } finally {
      rmSync(inRepo, { force: true });
    }
    return resolve(out);
  };

  /** Top-level nodes of a page with this exact name (find_nodes matches substrings and layers). */
  const topLevel = async (pageId, name) =>
    ((await call('get_page_tree', { depth: 1 }, pageId)).children ?? []).filter(n => n.name === name);

  const reopen = async () => { DOC = await resolveDoc(call); };
  await reopen();
  return { call, write, render, fill, within, named, page, topLevel, exportPng, reopen, close: () => closeBridge(p) };
}
