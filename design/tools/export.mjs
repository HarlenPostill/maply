// PNG of a node by id, or a screen by exact name (top level or in a Section): node design/tools/export.mjs <id|name> <out.png> [page] [scale]
// Writes anywhere (OpenPencil itself can only write inside the repo). Page defaults to Screens.
import { connect } from './opclient.mjs';
const [target, out, pageName = 'Screens', scale = '1'] = process.argv.slice(2);
if (!target || !out) { console.error('usage: export.mjs <id|name> <out.png> [page] [scale]'); process.exit(1); }
const op = await connect({ lock: false });
try {
  const page = (await op.call('list_pages', {})).pages.find(p => p.name === pageName)?.id;
  if (!page) throw new Error(`no page "${pageName}"`);
  // Screens sit inside Sections: look at the page's top level and one Section down
  const find = async () => {
    const tree = await op.call('get_page_tree', { depth: 3 }, page);
    const walk = (nodes, depth) => {
      for (const n of nodes ?? []) {
        if (n.name === target && n.type !== 'SECTION') return n.id;
        if (n.type === 'SECTION' && depth < 2) { const hit = walk(n.children, depth + 1); if (hit) return hit; }
      }
    };
    return walk(tree.children, 0);
  };
  const id = /^\d+:\d+$/.test(target) ? target : await find();
  if (!id) throw new Error(`no screen or node named "${target}" on ${pageName}`);
  console.log(await op.exportPng(id, out, page, { scale: +scale }));
} finally { await op.close(); }
