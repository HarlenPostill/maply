// Writes an empty .fig with OpenPencil's own encoder (and so its full kiwi schema).
// A .fig carries its schema; a file made by another tool can lack enum values OpenPencil writes.
// Usage: node design/build/_blank.mjs <out.fig>
import { writeFileSync } from 'node:fs';
const NM = '/opt/homebrew/lib/node_modules/@open-pencil/mcp/node_modules/@open-pencil';
const { SceneGraph } = await import(`${NM}/scene-graph/dist/index.js`);
const { exportFigFile } = await import(`${NM}/core/dist/io/formats/fig/index.js`);
const graph = new SceneGraph();
const bytes = await exportFigFile(graph, { documentName: 'maply' });
writeFileSync(process.argv[2], bytes);
console.log(process.argv[2], bytes.length, 'bytes');
process.exit(0);
