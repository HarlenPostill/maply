// Builds the Cover, Foundations and Components pages of the Maply design system.
// Usage: node design/build/system.mjs [cover|foundations|components]   (no args = all; re-runnable)
import { readFileSync } from 'node:fs';
import {
  connect, c, T, I, abs, W, H, SF, SFR, TYPE, GLASS, GLASS_STRONG, statusBar, homeIndicator, tabBar,
  accessory, glassButton, mapControls, sheetHeader, gradeStrip, chip, pill, divider, line, MAP, ROOT, OUT,
} from './lib.mjs';
import { fromTo, routeCard } from './screens.mjs';
import { ROUTES } from './routes.mjs';

const BOARD = 1440;
const tokensFile = JSON.parse(readFileSync(`${ROOT}/design/tokens/Color/Light.tokens.json`, 'utf8'));
const board = (name, inner, { w = BOARD, gap = 40, p = 64, bg = 'bg/card' } = {}) =>
  `<Frame name="${name}" w={${w}} flex="col" gap={${gap}} p={${p}} bg=${c(bg)} rounded={32}>${inner}</Frame>`;
const h1 = s => T(s, 'largeTitle', { name: 'title', size: 48, lh: 54 });
const h2 = s => T(s, 'title1', { name: 'heading' });
const para = (s, width = 760) => T(s, 'body', { name: 'text', col: 'label/secondary', width });

// ── Cover ───────────────────────────────────────────────────────────────────────────────────────
const cover = () => {
  const state = (icon, tint, title, body, points) => `<Frame name="State/${title}" w={620} rounded={28} bg=${c('bg/canvas')} flex="col" gap={14} p={32}>
      <Frame name="head" flex="row" items="center" gap={14}><Frame name="tile" w={56} h={56} rounded={28} bg=${c(tint)} flex="row" items="center" justify="center">${I(icon, 30, 'label/inverse')}</Frame>${T(title, 'title1', { name: 'title' })}</Frame>
      ${T(body, 'body', { name: 'body', col: 'label/secondary', width: 556 })}
      ${points.map(pt => `<Frame name="point" flex="row" gap={10} items="start">${I('mdi:check-circle', 18, tint)}${T(pt, 'subhead', { name: 'text', width: 520 })}</Frame>`).join('')}
    </Frame>`;
  return board('Cover', `
    <Frame name="mast" flex="col" gap={12}>
      ${T('MAPLY · PETAL PATH', 'footnoteStrong', { name: 'eyebrow', col: 'petal/rose' })}
      ${h1('Redesign: one app, two states')}
      ${para('The current app forces a map into a game screen, and it works for neither. This file splits them into two native tabs that share one map, one design language and one trip. Play is the 3D walking game. Routes is step-free walking directions built on Maply’s surveyed footpath data.', 900)}
    </Frame>
    <Frame name="states" flex="row" gap={40}>
      ${state('mdi:sparkles', 'petal/rose', 'Play', 'The 3D game stays full bleed. Its chrome becomes Liquid Glass so it matches Routes.', ['Street pill, wardrobe, back to me, joystick', 'A planned trip follows you in as the bottom accessory', 'SF Pro Rounded for game labels'])}
      ${state('mdi:map-marker-path', 'tint/blue', 'Routes', 'Apple Maps structure, walking only. The detail moves from transport mode to the route itself.', ['Search is the native search tab: it expands into the field', 'My Location → destination, swap, avoid filters', 'Slope, surface, evidence and barriers on every route', 'Several routes compared, with their problems shown'])}
    </Frame>
    <Frame name="notes" flex="row" gap={40}>
      <Frame name="Principles" w={620} flex="col" gap={10}>${h2('Principles')}${[
        'Say how sure we are. Seen, unclear and unknown are different, and the UI keeps them apart.',
        'Lead with the person’s limits. Every number is read against their mobility profile.',
        'Show the problem, then the way around it. A barrier always comes with "avoid this".',
        'Colour never stands alone: every slope colour also has an icon, label or number.'].map(t => `<Frame name="p" flex="row" gap={10}>${I('mdi:circle-small', 20, 'label/secondary')}${T(t, 'callout', { name: 'text', width: 560 })}</Frame>`).join('')}</Frame>
      <Frame name="API gaps" w={620} flex="col" gap={10}>${h2('Needs from the route API')}${[
        'Alternatives: /v1/route-preview returns one route. R4 and R5 assume up to three.',
        'Times: no ETA today. Times here use the profile’s pace (3.6 km/h).',
        'Grade per point for the slope chart. Today it is metres per band, per leg.',
        'Steps: turn-by-turn instructions are not in the response yet.'].map(t => `<Frame name="p" flex="row" gap={10}>${I('mdi:alert-circle-outline', 18, 'grade/moderate')}${T(t, 'callout', { name: 'text', width: 560 })}</Frame>`).join('')}</Frame>
    </Frame>
    <Frame name="pages" flex="col" gap={6}>${h2('In this file')}${para('Foundations: colour, type, slope scale, map lines, materials. Components: every reusable piece. Screens: P1 Play, then R1–R9, the Routes flow from search to arrival. All screens are 402 × 874 (iPhone 17 Pro). Built by design/build/*.mjs, so re-run them rather than editing by hand.', 1200)}</Frame>
  `);
};

// ── Foundations ─────────────────────────────────────────────────────────────────────────────────
const foundations = () => {
  const groups = Object.entries(tokensFile).map(([g, vals]) => `<Frame name="Colour/${g}" flex="col" gap={12}>
      ${T(g, 'headline', { name: 'group' })}
      <Frame name="swatches" flex="row" gap={12}>${Object.entries(vals).map(([k, v]) => `<Frame name="${g}/${k}" w={112} flex="col" gap={6}>
        <Frame name="swatch" w={112} h={72} rounded={14} bg=${c(`${g}/${k}`)} stroke=${c('line/separator')} strokeWidth={1} />
        ${T(k, 'footnoteStrong', { name: 'name' })}${T(v.$value, 'caption', { name: 'hex', col: 'label/secondary' })}
      </Frame>`).join('')}</Frame>
    </Frame>`).join('');
  const type = Object.entries(TYPE).map(([k, t]) => `<Frame name="Type/${k}" flex="row" items="center" gap={24}>
      <Frame name="meta" w={220} flex="col">${T(k, 'subheadStrong', { name: 'style' })}${T(`${t.size}/${t.lh} · ${t.w}`, 'caption', { name: 'spec', col: 'label/secondary' })}</Frame>
      ${T('Turn right onto Park St', k, { name: 'sample' })}
    </Frame>`).join('');
  const band = (g, label, range, use) => `<Frame name="Grade/${g}" w={300} rounded={20} bg=${c(`grade/${g}Soft`)} flex="col" gap={8} p={20}>
      <Frame name="head" flex="row" items="center" gap={8}><Frame name="swatch" w={28} h={8} rounded={4} bg=${c(`grade/${g}`)} />${T(label, 'title3', { name: 'label', col: `grade/${g}` })}</Frame>
      ${T(range, 'headline', { name: 'range' })}${T(use, 'subhead', { name: 'use', col: 'label/secondary', width: 260 })}
    </Frame>`;
  const lineRow = (name, jsx, note) => `<Frame name="Line/${name}" flex="row" items="center" gap={24}>
      <Frame name="sample" w={200} h={24}>${jsx}</Frame>
      <Frame name="text" flex="col">${T(name, 'subheadStrong', { name: 'name' })}${T(note, 'footnote', { name: 'note', col: 'label/secondary', width: 480 })}</Frame>
    </Frame>`;
  const seg = (stroke, width, opts = {}) => line([[8, 12], [192, 12]], { stroke, width, ...opts });
  return board('Foundations', `
    ${h1('Foundations')}
    <Frame name="Colour" flex="col" gap={28}>${h2('Colour')}${para('Bound as variables in the Color collection. The routing UI uses system colours; the game keeps the petal palette from the current app.')}${groups}</Frame>
    <Frame name="Slope scale" flex="col" gap={16}>${h2('Slope scale')}${para('Bands match the route API (grade_m): gentle under 5%, moderate 5–8.33% (1 in 12), steep beyond. Profiles set their own limit, and the limit line is drawn on every chart.')}
      <Frame name="bands" flex="row" gap={20}>${band('gentle', 'Gentle', 'Under 5%', 'Default comfortable range. No warning.')}${band('moderate', 'Moderate', '5–8.3%', 'Shown as a warning above the person’s limit.')}${band('steep', 'Steep', 'Over 8.3%', 'Avoided when possible; a barrier when not.')}${band('none', 'No data', 'Not measured', 'Grey, never green. Unknown is not the same as fine.')}</Frame>
    </Frame>
    <Frame name="Map lines" flex="col" gap={16}>${h2('Map lines')}
      ${lineRow('Selected route', `${seg(c('route/selectedEdge'), 12)}${seg(c('route/selected'), 9)}`, 'Blue core on a darker casing, drawn above everything else.')}
      ${lineRow('Alternative route', `${seg(c('route/altEdge'), 10)}${seg(c('route/alt'), 7)}`, 'Light blue. Tap the line or its callout to select it.')}
      ${lineRow('Slope overlay', `${seg(c('route/selected'), 9)}${line([[70, 12], [130, 12]], { stroke: c('grade/moderate'), width: 9 })}${line([[130, 12], [192, 12]], { stroke: c('grade/steep'), width: 9 })}`, 'Moderate and steep stretches are painted over the route in their band colour.')}
      ${lineRow('Surveyed footpath', seg(c('evidence/observed'), 3, { opacity: 0.55 }), 'Coverage layer on the Routes home: streets Maply has photographed.')}
      ${lineRow('Uncertain evidence', seg(c('evidence/uncertain'), 5, { dash: '10, 6' }), 'Dashed: seen, but the photo did not settle it.')}
      ${lineRow('Unknown / mapped only', seg(c('evidence/unknown'), 5, { dash: '2, 6' }), 'Dotted: OpenStreetMap path that nobody has surveyed (plan tier mapped_paths).')}
    </Frame>
    <Frame name="Type" flex="col" gap={16}>${h2('Type')}${para('SF Pro for everything people read, at iOS text styles. SF Pro Rounded only for game chrome. Numbers use tabular figures in code (.monospacedDigit()).')}${type}</Frame>
    <Frame name="Materials" flex="col" gap={16}>${h2('Materials')}${para('Liquid Glass for everything that floats over the map: tab bar, accessory, map controls, callouts, sheets. Cards inside sheets are solid. On the canvas, glass is approximated as translucent white with a bright rim; in code use .glassEffect() and .buttonStyle(.glass).')}
      <Frame name="Glass on map" w={760} h={200} rounded={28} overflow="hidden">
        <Frame name="map image" ${abs(-260, -400)} w={${MAP.w}} h={${MAP.h}} bg="#F4F1EA" />
        <Frame name="Glass" ${abs(32, 40)} w={220} h={56} rounded={28} ${GLASS} flex="row" items="center" justify="center">${T('Glass', 'headline', { name: 'label' })}</Frame>
        <Frame name="Glass strong" ${abs(280, 40)} w={220} h={56} rounded={28} ${GLASS_STRONG} flex="row" items="center" justify="center">${T('Glass, strong (sheets)', 'headline', { name: 'label' })}</Frame>
        <Frame name="Card" ${abs(528, 40)} w={200} h={120} rounded={18} bg=${c('bg/card')} flex="row" items="center" justify="center">${T('Card (inside sheets)', 'headline', { name: 'label' })}</Frame>
      </Frame>
    </Frame>
  `);
};

// ── Components ──────────────────────────────────────────────────────────────────────────────────
// Each is drawn by the same helper the screens use, then converted to a component.
const COMPONENTS = () => {
  const r = ROUTES;
  const issuePin = (icon, bg, name) => `<Frame name="Pin/${name}" w={28} h={28} rounded={14} bg=${c(bg)} stroke="#FFFFFF" strokeWidth={2.5} shadow="0 2 6 #00000040" flex="row" items="center" justify="center">${I(icon, 15, 'label/inverse')}</Frame>`;
  return [
    ['Navigation', [
      ['Status bar', `<Frame name="Status bar" w={${W}} h={54} bg=${c('bg/canvas')}>${statusBar()}</Frame>`],
      ['Tab bar/Routes', `<Frame name="Tab bar/Routes" w={${W}} h={90}>${tabBar({ active: 'Routes', y: 14 })}</Frame>`],
      ['Tab bar/Play', `<Frame name="Tab bar/Play" w={${W}} h={90}>${tabBar({ active: 'Play', y: 14 })}</Frame>`],
      ['Tab bar/Search', `<Frame name="Tab bar/Search" w={${W}} h={84}>${tabBar({ active: 'Routes', mode: 'search', query: "St Mary's", y: 14 })}</Frame>`],
      ['Bottom accessory/Trip', `<Frame name="Bottom accessory/Trip" w={${W}} h={68}>${accessory(`<Frame name="icon" w={36} h={36} rounded={18} bg=${c('route/selected')} flex="row" items="center" justify="center">${I('mdi:walk', 20, 'label/inverse')}</Frame><Frame name="text" flex="col" grow={1}>${T("To St Mary's Cathedral", 'subheadStrong', { name: 'title' })}${T('15 min · Smoothest · paused', 'caption', { name: 'subtitle', col: 'label/secondary' })}</Frame>${I('mdi:navigation', 22, 'tint/blue')}`, 8)}</Frame>`],
      ['Home indicator', `<Frame name="Home indicator" w={${W}} h={20}>${homeIndicator().replace(`y={${H - 13}}`, 'y={8}')}</Frame>`],
    ]],
    ['Map chrome', [
      ['Glass button', glassButton('mdi:tshirt-crew', { name: 'Glass button' })],
      ['Map controls', mapControls(['mdi:navigation', 'mdi:layers-outline'], 0, 0).replace(/position="absolute" x=\{0\} y=\{0\} /, '')],
      ['Mobility profile pill', `<Frame name="Mobility profile pill" h={44} pl={6} pr={14} rounded={22} ${GLASS} flex="row" items="center" gap={8}><Frame name="icon" w={32} h={32} rounded={16} bg=${c('tint/blue')} flex="row" items="center" justify="center">${I('mdi:wheelchair', 18, 'label/inverse')}</Frame><Frame name="text" flex="col">${T('Manual wheelchair', 'footnoteStrong', { name: 'profile' })}${T('Up to 5% · no steps', 'caption', { name: 'limits', col: 'label/secondary' })}</Frame></Frame>`],
      ['Callout/Selected', `<Frame name="Callout/Selected" w={112} flex="col" px={10} py={6} rounded={12} bg=${c('route/selected')} shadow="0 4 12 #0A7AFF55">${T('15 min', 'footnoteStrong', { name: 'time', col: 'label/inverse' })}<Frame name="sub" flex="row" items="center" gap={4}>${I('mdi:check-circle', 12, 'label/inverse')}${T('No barriers', 'caption2', { name: 'issues', col: 'label/inverse' })}</Frame></Frame>`],
      ['Callout/Alternative', `<Frame name="Callout/Alternative" w={104} flex="col" px={10} py={6} rounded={12} ${GLASS_STRONG}>${T('14 min', 'footnoteStrong', { name: 'time' })}<Frame name="sub" flex="row" items="center" gap={4}>${I('mdi:alert', 12, 'grade/steep')}${T('2 barriers', 'caption2', { name: 'issues' })}</Frame></Frame>`],
      ['Pin/Steep', issuePin('mdi:trending-up', 'grade/steep', 'Steep')],
      ['Pin/No kerb ramp', issuePin('mdi:wheelchair-accessibility', 'grade/steep', 'No kerb ramp')],
      ['Pin/Steps', issuePin('mdi:stairs', 'grade/steep', 'Steps')],
      ['Pin/Surface', issuePin('mdi:grain', 'grade/moderate', 'Surface')],
      ['Pin/Info', issuePin('mdi:information', 'grade/moderate', 'Info')],
      ['Pin/Not surveyed', issuePin('mdi:help', 'evidence/unknown', 'Not surveyed')],
    ]],
    ['Routing', [
      ['Sheet header', `<Frame name="Sheet header" w={354}>${sheetHeader('Directions')}</Frame>`],
      ['From/To', fromTo()],
      ['Route card/Selected', routeCard(r.A, { selected: true }).replace('name="Route card/A"', 'name="Route card/Selected"')],
      ['Route card/Unknowns', routeCard(r.B).replace('name="Route card/B"', 'name="Route card/Unknowns"')],
      ['Route card/Barriers', routeCard(r.C).replace('name="Route card/C"', 'name="Route card/Barriers"')],
      ['Slope strip', gradeStrip(r.C.strip, 240, 8)],
      ['Chip/Gentle', chip('Smoothest', { icon: 'mdi:check-decagram', name: 'Chip/Gentle' })],
      ['Chip/Moderate', chip('Driveway dip', { icon: 'mdi:information', tint: 'grade/moderate', name: 'Chip/Moderate' })],
      ['Chip/Steep', chip('Steps at entrance', { icon: 'mdi:stairs', tint: 'grade/steep', name: 'Chip/Steep' })],
      ['Chip/No data', chip('Not surveyed', { icon: 'mdi:help-circle', tint: 'grade/none', name: 'Chip/No data' })],
      ['Pill/Off', pill('Now', { name: 'Pill/Off' })],
      ['Pill/On', pill('Avoid 3', { icon: 'mdi:tune-variant', on: true, name: 'Pill/On' })],
    ]],
  ];
};

const want = process.argv.slice(2);
const op = await connect();
try {
  const del = async (page, name) => { for (const old of await op.topLevel(page, name)) await op.call('delete_nodes', { ids: [old.id] }, page); };
  const fillMaps = async (rootId, page) => {
    for (const n of await op.within(rootId, `//*[@name='map image']`, page))
      await op.call('set_image_fill', { id: n.id, image_path: MAP.img, scale_mode: 'FILL' }, page);
  };
  if (!want.length || want.includes('cover')) {
    const page = await op.page('Cover');
    await del(page, 'Cover');
    const r = await op.render(page, cover(), { x: 0, y: 0 });
    await op.exportPng(r.id, `${OUT}/cover.png`, page, { scale: 1 });
    console.log('cover');
  }
  if (!want.length || want.includes('foundations')) {
    const page = await op.page('Foundations');
    await del(page, 'Foundations');
    const r = await op.render(page, foundations(), { x: 0, y: 0 });
    await fillMaps(r.id, page);
    await op.exportPng(r.id, `${OUT}/foundations.png`, page, { scale: 1 });
    console.log('foundations');
  }
  if (!want.length || want.includes('components')) {
    const page = await op.page('Components');
    let x = 0;
    for (const [section, items] of COMPONENTS()) {
      await del(page, section);
      // A column per section: a label, then each component under its name
      const col = await op.render(page, `<Frame name="${section}" w={460} flex="col" gap={28} p={28} rounded={28} bg=${c('bg/canvas')}>${T(section, 'title1', { name: 'section' })}</Frame>`, { x, y: 0 });
      for (const [name, jsx] of items) {
        const holder = await op.render(page, `<Frame name="label:${name}" flex="col" gap={8}>${T(name, 'footnoteStrong', { name: 'label', col: 'label/secondary' })}</Frame>`, { parent_id: col.id });
        const node = await op.render(page, jsx, { parent_id: holder.id, defs: true });
        await op.call('convert_to_components', { ids: [node.id] }, page).catch(e => console.warn(name, e.message));
      }
      await op.exportPng(col.id, `${OUT}/components-${section.toLowerCase().replace(/ /g, '-')}.png`, page, { scale: 1 });
      x += 520;
      console.log(`components: ${section}`);
    }
  }
  // the default "Page 1" from the blank file goes once the real pages exist
  const pages = (await op.call('list_pages', {})).pages;
  const p1 = pages.find(p => p.name === 'Page 1');
  if (p1) console.log('note: "Page 1" (blank starter page) still exists');
} finally {
  await op.close();
}
