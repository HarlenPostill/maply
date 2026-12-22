// Labels the rows on the Screens page and clears the starter page's probe layer. Re-runnable.
import { connect, c, T } from './lib.mjs';

const LABELS = [
  ['label:Play', 'Play tab · game state', 'The 3D world, with Liquid Glass HUD and a trip carried over from Routes', 0, -120],
  ['label:Routes', 'Routes tab · routing state', 'R1 home → R2 search → R3 place → R4 directions → R5 compare → R6 detail → R7 barrier → R8 walking · R9 profile', 0, 980],
];
const op = await connect();
try {
  const start = (await op.call('list_pages', {})).pages.find(p => p.name === 'Page 1');
  if (start) for (const n of await op.topLevel(start.id, 'probe')) await op.call('delete_nodes', { ids: [n.id] }, start.id);
  const page = await op.page('Screens');
  for (const [name, title, sub, x, y] of LABELS) {
    for (const old of await op.topLevel(page, name)) await op.call('delete_nodes', { ids: [old.id] }, page);
    await op.render(page, `<Frame name="${name}" flex="col" gap={6}>${T(title, 'largeTitle', { name: 'title', size: 44, lh: 50 })}${T(sub, 'title3', { name: 'subtitle', col: 'label/secondary', weight: 400 })}</Frame>`, { x, y });
  }
  console.log('labels done');
} finally {
  await op.close();
}
