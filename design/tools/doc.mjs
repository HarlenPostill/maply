// Which OpenPencil document a script writes to: `OP_FILE` (a .fig path), or the main file.
// Every call names it, so several builders can each work in their own copy at once: a call that
// names no document lands in whichever tab is active, which could be someone else's copy.
import { resolve } from 'node:path';

export const OP_FILE = resolve(process.env.OP_FILE ?? 'design/maply.fig');

const sleep = ms => new Promise(r => setTimeout(r, ms));

/** The open document for OP_FILE, opening it if needed. `call(name, args)` must not inject one. */
export async function resolveDoc(call) {
  const find = async () =>
    ((await call('list_documents', {}).catch(() => ({ documents: [] }))).documents ?? []).find(
      d => d.path === OP_FILE
    );
  let doc = await find();
  if (!doc) {
    // Opening a big file can outlast the 20s RPC limit: keep checking for the tab
    await call('open_document', { path: OP_FILE }).catch(e => {
      if (!/timeout/i.test(e.message)) throw e;
    });
    for (let i = 0; i < 30 && !doc; i++) {
      doc = await find();
      if (!doc) await sleep(2000);
    }
  }
  if (!doc) throw new Error(`couldn't open ${OP_FILE}`);
  return doc.id;
}
