// Usage: node mcp.mjs '<json array of {name, arguments}>' | --list | --schema <tool…>
// --schema prints each tool's arguments (? = optional), so calls aren't guessed.
import { spawn } from 'node:child_process';
import { closeBridge, holdLock } from './session.mjs';
const bin = process.env.OPENPENCIL_MCP_BIN ?? 'openpencil-mcp';
const p = spawn(bin, [], { stdio: ['pipe', 'pipe', 'pipe'], env: { ...process.env, OPENPENCIL_MCP_ROOT: process.cwd() } });
p.stderr.on('data', d => process.stderr.write(d));
let buf = ''; const waiters = new Map(); let id = 0;
p.stdout.on('data', d => { buf += d; let i; while ((i = buf.indexOf('\n')) >= 0) { const line = buf.slice(0, i); buf = buf.slice(i + 1); if (!line.trim()) continue; const m = JSON.parse(line); if (m.id != null && waiters.has(m.id)) { waiters.get(m.id)(m); waiters.delete(m.id); } } });
const req = (method, params) => new Promise(r => { const n = ++id; waiters.set(n, r); p.stdin.write(JSON.stringify({ jsonrpc: '2.0', id: n, method, params }) + '\n'); });
const init = await req('initialize', { protocolVersion: '2025-06-18', capabilities: {}, clientInfo: { name: 'cli', version: '1' } });
p.stdin.write(JSON.stringify({ jsonrpc: '2.0', method: 'notifications/initialized' }) + '\n');
const arg = process.argv[2];
if (arg === '--schema') {
  const r = await req('tools/list', {});
  for (const name of process.argv.slice(3)) {
    const t = r.result.tools.find(x => x.name === name);
    if (!t) { console.log(`${name}: no such tool`); continue; }
    const props = t.inputSchema.properties ?? {};
    const req_ = t.inputSchema.required ?? [];
    const args = Object.entries(props).filter(([k]) => !['document_id', 'page_id'].includes(k))
      .map(([k, v]) => `${k}${req_.includes(k) ? '' : '?'}${v.enum ? `=${v.enum.join('|')}` : v.type ? `:${v.type}` : ''}`);
    console.log(`${name}(${args.join(', ')})`);
  }
} else if (arg === '--list') {
  const r = await req('tools/list', {});
  for (const t of r.result.tools) console.log(process.argv[3] ? JSON.stringify(t) : `${t.name}: ${(t.description||'').split('\n')[0].slice(0,160)}`);
} else {
  const calls = JSON.parse(arg.startsWith('@') ? (await import('node:fs')).readFileSync(arg.slice(1), 'utf8') : arg);
  // Reads can run beside a builder; a write needs the lock
  const READ = /^(get_|list_|find_|query_|describe|export_|analyze_|diff_|search_|preview_|lint$)/;
  if (calls.some(c => !READ.test(c.name))) holdLock('mcp.mjs');
  // Name the document (OP_FILE, or the main file) on every call that works on one
  const { resolveDoc } = await import('./doc.mjs');
  const raw = async (name, args) => { const r = await req('tools/call', { name, arguments: args }); const t = r.result?.content?.[0]?.text; if (r.result?.isError) throw new Error(t); return JSON.parse(t); };
  const NO_DOC = new Set(['list_documents', 'open_document', 'create_document', 'list_recent_documents', 'get_settings', 'update_settings', 'search_icons', 'search_web']);
  const DOC = calls.some(c => !NO_DOC.has(c.name)) ? await resolveDoc(raw) : null;
  for (const c of calls) {
    if (DOC && !NO_DOC.has(c.name)) c.arguments = { document_id: DOC, ...c.arguments };
    let r = await req('tools/call', c);
    // Reads retry on timeouts (the first calls after a restart often time out); writes never do
    for (let i = 0; i < 3 && READ.test(c.name) && /timeout/i.test(r.result?.content?.[0]?.text ?? ''); i++) {
      await new Promise(s => setTimeout(s, 4000));
      r = await req('tools/call', c);
    }
    const out = r.error ? JSON.stringify(r.error) : r.result.content.map(x => x.text ?? `[${x.type}]`).join('\n');
    console.log(`== ${c.name}${r.result?.isError ? ' (ERROR)' : ''}\n${out.slice(0, +(process.env.OP_MAX || 4000))}`);
  }
}
await closeBridge(p);
