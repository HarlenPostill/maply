// Builds the Screens page: the Play tab (game state) and the Routes tab flow (routing state).
// Usage: node design/build/screens.mjs [screen-id…]   (no args = every screen; re-runnable)
import {
  connect, c, T, I, abs, W, H, SFR, GLASS, GLASS_STRONG, statusBar, homeIndicator, tabBar, accessory,
  glassButton, mapControls, sheet, sheetHeader, mapView, routeLine, gradeSegment, pin, puck, destPin,
  callout, gradeStrip, chip, pill, divider, row, line, ASSET, OUT, freshPage, MAP,
} from './lib.mjs';
import { ROUTES, ORDER, START, DEST } from './routes.mjs';

const CW = W - 32; // content width inside a 16pt margin
const SW = W - 16 - 32; // content width inside an inset sheet

const screen = (name, inner, bg = 'bg/canvas') =>
  `<Frame name="${name}" w={${W}} h={${H}} bg=${c(bg)} overflow="hidden">${inner}</Frame>`;

// ── Shared pieces ───────────────────────────────────────────────────────────────────────────────
export const fromTo = (to = "St Mary's Cathedral", width = SW) =>
  `<Frame name="From/To" w={${width}} rounded={16} bg=${c('bg/card')} flex="row" items="center" pr={10}>
    <Frame name="stops" flex="col" grow={1} pl={14}>
      <Frame name="From" flex="row" items="center" gap={12} h={50}>
        <Frame name="dot" w={22} h={22} rounded={11} bg=${c('tint/blue')} flex="row" items="center" justify="center">${I('mdi:navigation', 12, 'label/inverse')}</Frame>
        ${T('My Location', 'body', { name: 'from', col: 'tint/blue' })}
      </Frame>
      <Frame name="rule" flex="row" items="center" gap={12}><Frame name="spine" w={22} h={1} /><Frame name="line" w={${width - 110}} h={1} bg=${c('line/separator')} /></Frame>
      <Frame name="To" flex="row" items="center" gap={12} h={50}>
        <Frame name="dot" w={22} h={22} rounded={11} bg=${c('tint/red')} flex="row" items="center" justify="center">${I('mdi:map-marker', 13, 'label/inverse')}</Frame>
        ${T(to, 'body', { name: 'to' })}
      </Frame>
    </Frame>
    <Frame name="swap" w={36} h={36} rounded={18} bg=${c('bg/fill')} flex="row" items="center" justify="center">${I('mdi:swap-vertical', 20, 'label/secondary')}</Frame>
  </Frame>`;

export const routeCard = (r, { selected = false, width = SW } = {}) => {
  const [btxt, btint, bicon] = r.badge;
  const [iic, itxt, itint] = r.issue;
  return `<Frame name="Route card/${r.key}" w={${width}} rounded={18} bg=${c('bg/card')} ${selected ? `stroke=${c('route/selected')} strokeWidth={2}` : ''} flex="row" items="center" gap={12} p={14}>
    <Frame name="body" flex="col" gap={6} grow={1}>
      <Frame name="top" flex="row" items="center" gap={8}>${T(r.time, 'stat', { name: 'time', size: 24, lh: 28 })}${chip(btxt, { icon: bicon, tint: btint, soft: btint === 'tint/blue' ? 'tint/blueSoft' : `${btint}Soft`, name: 'badge', h: 24, px: 8, size: 'captionStrong' })}</Frame>
      ${T(`${r.arrive} · ${r.dist} · max ${r.maxSlope}`, 'subhead', { name: 'meta', col: 'label/secondary' })}
      ${gradeStrip(r.strip, width - 28 - 76 - 12, 6)}
      <Frame name="issues" flex="row" items="center" gap={5}>${I(iic, 15, itint)}${T(itxt, 'footnoteStrong', { name: 'issue', col: itint })}</Frame>
    </Frame>
    <Frame name="Details" w={64} h={64} rounded={14} bg=${c('tint/blueSoft')} flex="col" items="center" justify="center" gap={2}>${I('mdi:chevron-double-right', 22, 'tint/blue')}${T('Details', 'captionStrong', { name: 'label', col: 'tint/blue' })}</Frame>
  </Frame>`;
};

const keyboard = () => {
  const key = (k, w = 33) => `<Frame name="key ${k}" w={${w}} h={42} rounded={8} bg="#FFFFFF" shadow="0 1 0 #00000040" flex="row" items="center" justify="center">${T(k, 'title3', { name: 'k', size: 22, weight: 400 })}</Frame>`;
  const rowK = (keys, pad = 0) => `<Frame name="row" flex="row" gap={6} px={${3 + pad}}>${keys.split('').map(k => key(k)).join('')}</Frame>`;
  const fn = (inner, w) => `<Frame name="fn" w={${w}} h={42} rounded={8} bg="#ABB0BA" shadow="0 1 0 #00000040" flex="row" items="center" justify="center">${inner}</Frame>`;
  return `<Frame name="Keyboard" ${abs(0, H - 300)} w={${W}} h={300} bg="#D2D5DBF2" flex="col" items="center" gap={12} pt={10}>
    ${rowK('qwertyuiop')}${rowK('asdfghjkl', 18)}
    <Frame name="row" flex="row" gap={6} items="center">${fn(I('mdi:arrow-up-bold-outline', 22), 44)}<Frame name="letters" flex="row" gap={6}>${'zxcvbnm'.split('').map(k => key(k)).join('')}</Frame>${fn(I('mdi:backspace-outline', 22), 44)}</Frame>
    <Frame name="row" flex="row" gap={6} items="center">${fn(T('123', 'body', { name: 'k' }), 44)}${fn(I('mdi:emoticon-outline', 22), 44)}<Frame name="space" w={182} h={42} rounded={8} bg="#FFFFFF" shadow="0 1 0 #00000040" flex="row" items="center" justify="center">${T('space', 'body', { name: 'k' })}</Frame>${fn(T('search', 'body', { name: 'k', col: 'label/inverse' }), 88).replace('bg="#ABB0BA"', `bg=${c('tint/blue')}`)}</Frame>
  </Frame>`;
};

// A light coverage overlay: footpaths Maply has surveyed (observed evidence), drawn thin and green.
const COVERAGE = [
  [[139.3, -100], [133.3, 870]], [[300.6, -100], [305, 870]], [[-100, 792], [500, 798]], [[-100, 470], [500, 470]],
  [[100, 113.6], [320, 110.1]], [[-100, 299.2], [140, 298.2]], [[47.3, -100], [41.3, 870]], [[392.6, -100], [397, 870]],
];
const coverage = v => `<Frame name="Coverage (surveyed footpaths)" ${abs(0, 0)} w={${W}} h={${H}} opacity={0.55}>${COVERAGE.map((seg, i) => line(seg.map(v.p), { stroke: c('evidence/observed'), width: 3, name: `surveyed ${i + 1}` })).join('')}</Frame>`;

const allRoutes = (v, selected = 'A', { overlays = true } = {}) => {
  const alts = ORDER.filter(k => k !== selected);
  let out = alts.map(k => routeLine(v, ROUTES[k].pts, { selected: false, name: `Route ${k} (alternative)` })).join('');
  out += routeLine(v, ROUTES[selected].pts, { selected: true, name: `Route ${selected} (selected)` });
  if (overlays) {
    if (ROUTES.B.moderate) out += gradeSegment(v, ROUTES.B.moderate, 'moderate', selected === 'B' ? 9 : 7);
    if (ROUTES.C.steep) out += gradeSegment(v, ROUTES.C.steep, 'steep', selected === 'C' ? 9 : 7);
  }
  return out;
};
const ends = v => `${puck(v, START)}${destPin(v, DEST, { label: "St Mary's Cathedral" })}`;

// ── Screens ─────────────────────────────────────────────────────────────────────────────────────
const S = {};

// Play: the game state. The 3D world stays full bleed; HUD chrome is Liquid Glass, as on Routes.
S.P1 = () => screen('P1 · Play', `
  <Frame name="game image" ${abs(0, 0)} w={${W}} h={${H}} bg="#CFE3B2" />
  ${statusBar()}
  <Frame name="Street" ${abs(16, 62)} h={40} px={14} rounded={20} ${GLASS} flex="row" items="center" gap={6}>${I('mdi:map-marker', 16, 'petal/ink')}${T('Hyde Park', 'subheadStrong', { name: 'street', col: 'petal/ink', font: SFR })}</Frame>
  ${glassButton('mdi:tshirt-crew', { x: W - 64, y: 58, name: 'Wardrobe', col: 'petal/ink' })}
  ${glassButton('mdi:crosshairs-gps', { x: W - 64, y: 114, name: 'Back to me', col: 'petal/ink' })}
  <Frame name="Destination pointer" ${abs(118, 112)} h={40} px={12} rounded={20} ${GLASS} flex="row" items="center" gap={8}>
    <Frame name="arrow" w={26} h={26} rounded={13} bg=${c('petal/rose')} flex="row" items="center" justify="center">${I('mdi:navigation', 14, 'label/inverse')}</Frame>
    ${T("St Mary's · 1.1 km", 'subheadStrong', { name: 'distance', col: 'petal/ink', font: SFR })}
  </Frame>
  <Frame name="Joystick" ${abs(24, 566)} w={124} h={124} rounded={62} bg="#FFFFFF33" stroke="#FFFFFFB3" strokeWidth={3} flex="row" items="center" justify="center">
    <Frame name="knob" w={56} h={56} rounded={28} bg=${c('petal/cream')} shadow="0 4 12 #00000033" flex="row" items="center" justify="center"><Frame name="dot" w={22} h={22} rounded={11} bg="#BDBA9A" /></Frame>
  </Frame>
  ${accessory(`
    <Frame name="icon" w={36} h={36} rounded={18} bg=${c('route/selected')} flex="row" items="center" justify="center">${I('mdi:walk', 20, 'label/inverse')}</Frame>
    <Frame name="text" flex="col" grow={1}>${T("To St Mary's Cathedral", 'subheadStrong', { name: 'title' })}${T('15 min · Smoothest · paused', 'caption', { name: 'subtitle', col: 'label/secondary' })}</Frame>
    ${I('mdi:navigation', 22, 'tint/blue')}`)}
  ${tabBar({ active: 'Play' })}
  ${homeIndicator()}
`);

// R1: Routes home. Map first; the mobility profile is always visible; favourites float above tabs.
S.R1 = () => {
  const v = mapView({ s: 1, focus: [170, 640], at: [201, 382] });
  const fav = (icon, title, sub, tint = 'tint/blue') =>
    `<Frame name="Favourite/${title}" w={74} flex="col" items="center" gap={4}>
      <Frame name="tile" w={54} h={54} rounded={27} bg=${c(tint)} flex="row" items="center" justify="center">${I(icon, 26, 'label/inverse')}</Frame>
      ${T(title, 'footnoteStrong', { name: 'title', align: 'center', width: 74 })}${T(sub, 'caption', { name: 'subtitle', col: 'label/secondary', align: 'center', width: 74 })}
    </Frame>`;
  return screen('R1 · Routes', `
    ${v.jsx}${coverage(v)}${puck(v, START)}
    ${statusBar()}
    <Frame name="Mobility profile" ${abs(16, 62)} h={44} pl={6} pr={14} rounded={22} ${GLASS} flex="row" items="center" gap={8}>
      <Frame name="icon" w={32} h={32} rounded={16} bg=${c('tint/blue')} flex="row" items="center" justify="center">${I('mdi:wheelchair', 18, 'label/inverse')}</Frame>
      <Frame name="text" flex="col">${T('Manual wheelchair', 'footnoteStrong', { name: 'profile' })}${T('Up to 5% · no steps', 'caption', { name: 'limits', col: 'label/secondary' })}</Frame>
    </Frame>
    ${mapControls(['mdi:navigation', 'mdi:layers-outline'])}
    <Frame name="Coverage key" ${abs(16, 114)} h={28} px={10} rounded={14} ${GLASS} flex="row" items="center" gap={6}><Frame name="swatch" w={16} h={4} rounded={2} bg=${c('evidence/observed')} />${T('Surveyed footpaths', 'caption', { name: 'label', col: 'label/secondary' })}</Frame>
    <Frame name="Favourites" ${abs(16, H - 21 - 62 - 12 - 176)} w={${CW}} rounded={30} ${GLASS_STRONG} flex="col" gap={10} p={16}>
      <Frame name="header" w={${CW - 32}} flex="row" justify="between" items="center">${T('Favourites', 'headline', { name: 'title' })}${T('More', 'subhead', { name: 'more', col: 'tint/blue' })}</Frame>
      <Frame name="items" w={${CW - 32}} flex="row" justify="between">
        ${fav('mdi:home', 'Home', '8 min')}${fav('mdi:briefcase', 'Work', 'Add', 'label/tertiary')}${fav('mdi:church', "St Mary's", '15 min', 'tint/red')}${fav('mdi:plus', 'Add', '', 'bg/fill').replace(`color=${c('label/inverse')}`, `color=${c('tint/blue')}`)}
      </Frame>
    </Frame>
    ${tabBar({ active: 'Routes' })}
    ${homeIndicator()}
  `);
};

// R2: the search tab expanded (Tab role .search): the field and keyboard take over, results above.
S.R2 = () => {
  const v = mapView({ s: 1, focus: [180, 560], at: [201, 420] });
  const result = (icon, tint, title, sub, badge) =>
    `<Frame name="Result/${title}" w={${SW}} flex="row" items="start" gap={12} py={10}>
      <Frame name="tile" w={36} h={36} rounded={18} bg=${c(tint)} flex="row" items="center" justify="center">${I(icon, 19, 'label/inverse')}</Frame>
      <Frame name="text" flex="col" gap={4} grow={1}>${T(title, 'headline', { name: 'title' })}${T(sub, 'subhead', { name: 'subtitle', col: 'label/secondary' })}${badge}</Frame>
    </Frame>`;
  return screen('R2 · Search', `
    ${v.jsx}${statusBar()}
    <Frame name="Results sheet" ${abs(8, 58)} w={${W - 16}} h={${H - 300 - 58 - 80}} rounded={34} ${GLASS_STRONG} flex="col" gap={4} pt={16} px={16} overflow="hidden">
      <Frame name="filters" flex="row" gap={8}>${pill('Step-free entry', { icon: 'mdi:wheelchair', chevron: false, on: true })}${pill('Open now', { chevron: false })}${pill('Toilets', { chevron: false })}</Frame>
      ${result('mdi:church', 'tint/red', "St Mary's Cathedral", 'Cathedral · College St · 1.1 km', chip('Step-free entrance', { icon: 'mdi:check-circle', h: 22, px: 8, size: 'captionStrong' }))}
      ${divider(SW, 48)}
      ${result('mdi:school', 'label/tertiary', "St Mary's Cathedral College", 'School · Cathedral St · 1.4 km', chip('Entrance not surveyed', { icon: 'mdi:help-circle', tint: 'grade/none', h: 22, px: 8, size: 'captionStrong' }))}
      ${divider(SW, 48)}
      ${result('mdi:bank', 'grade/moderate', "St Mary's Crypt", 'Gallery · St Marys Rd · 1.2 km', chip('Steps at entrance', { icon: 'mdi:stairs', tint: 'grade/steep', h: 22, px: 8, size: 'captionStrong' }))}
    </Frame>
    ${tabBar({ active: 'Routes', mode: 'search', query: "St Mary's", y: H - 300 - 8 - 56 })}
    ${keyboard()}
    ${homeIndicator()}
  `);
};

// R3: the place card. Directions is the primary action; access facts come before photos and hours.
S.R3 = () => {
  const v = mapView({ s: 1.5, focus: DEST, at: [201, 230] });
  const fact = (label, value, col = 'label/primary', icon) =>
    `<Frame name="Fact/${label}" flex="col" gap={2} w={${(SW - 24) / 3}}>${T(label, 'caption', { name: 'label', col: 'label/secondary' })}<Frame name="value" flex="row" items="center" gap={4}>${icon ? I(icon, 15, col) : ''}${T(value, 'subheadStrong', { name: 'value', col })}</Frame></Frame>`;
  const access = (icon, tint, title, sub) =>
    `<Frame name="Access/${title}" w={${SW - 28}} flex="row" items="start" gap={12} py={8}>
      <Frame name="tile" w={30} h={30} rounded={15} bg=${c(`${tint}Soft`)} flex="row" items="center" justify="center">${I(icon, 17, tint)}</Frame>
      <Frame name="text" flex="col" gap={1}>${T(title, 'subheadStrong', { name: 'title' })}${T(sub, 'footnote', { name: 'subtitle', col: 'label/secondary', width: SW - 28 - 42 })}</Frame>
    </Frame>`;
  return screen('R3 · Place', `
    ${v.jsx}${coverage(v)}${destPin(v, DEST)}
    ${statusBar()}
    ${sheet(`
      <Frame name="Header" w={${SW}} flex="row" items="start" justify="between">
        <Frame name="titles" flex="col" gap={2}>${T("St Mary's Cathedral", 'title2', { name: 'title' })}${T('Cathedral · College St, Sydney', 'subhead', { name: 'subtitle', col: 'label/secondary' })}</Frame>
        <Frame name="actions" flex="row" gap={8}>${['mdi:share-variant', 'mdi:close'].map(ic => `<Frame name="${ic.split(':')[1]}" w={36} h={36} rounded={18} bg=${c('bg/fill')} flex="row" items="center" justify="center">${I(ic, 18, 'label/secondary')}</Frame>`).join('')}</Frame>
      </Frame>
      <Frame name="Buttons" w={${SW}} flex="row" gap={8}>
        <Frame name="Directions" grow={1} h={56} rounded={16} bg=${c('tint/blue')} flex="col" items="center" justify="center">${I('mdi:walk', 20, 'label/inverse')}${T('15 min', 'footnoteStrong', { name: 'label', col: 'label/inverse' })}</Frame>
        <Frame name="Save" w={88} h={56} rounded={16} bg=${c('tint/blueSoft')} flex="col" items="center" justify="center">${I('mdi:bookmark-outline', 20, 'tint/blue')}${T('Save', 'footnoteStrong', { name: 'label', col: 'tint/blue' })}</Frame>
        <Frame name="Website" w={88} h={56} rounded={16} bg=${c('tint/blueSoft')} flex="col" items="center" justify="center">${I('mdi:web', 20, 'tint/blue')}${T('Website', 'footnoteStrong', { name: 'label', col: 'tint/blue' })}</Frame>
      </Frame>
      <Frame name="Facts" w={${SW}} flex="row" gap={12} py={4}>${fact('Entrance', 'Step-free', 'grade/gentle', 'mdi:check-circle')}${fact('Footpaths', '94% surveyed')}${fact('Distance', '1.1 km')}</Frame>
      <Frame name="Getting there" w={${SW}} rounded={18} bg=${c('bg/card')} flex="col" px={14} py={6}>
        ${access('mdi:wheelchair', 'grade/gentle', 'Step-free entrance', 'Ramp beside the main steps, Cathedral Square side')}
        ${divider(SW - 28, 42)}
        ${access('mdi:road-variant', 'grade/gentle', 'Kerb ramps nearby', '11 of 12 crossings observed with a ramp')}
        ${divider(SW - 28, 42)}
        ${access('mdi:trending-up', 'grade/moderate', 'Steep street nearby', 'College St is 9% between Liverpool and Bathurst St')}
      </Frame>
    `, { y: 392 })}
    ${homeIndicator()}
  `);
};

// R4: Directions. Walking only, so no mode picker: the profile and avoid filters take its place.
S.R4 = () => {
  const v = mapView({ s: 0.38, focus: [232, 455], at: [201, 232] });
  return screen('R4 · Directions', `
    ${v.jsx}${allRoutes(v, 'A')}${ends(v)}
    ${statusBar()}
    ${sheet(`
      ${sheetHeader('Directions')}
      ${fromTo()}
      <Frame name="Options" w={${SW}} flex="row" gap={8}>${pill('Now')}${pill('Avoid 3', { icon: 'mdi:tune-variant', on: true })}${pill('Wheelchair', { icon: 'mdi:wheelchair' })}</Frame>
      <Frame name="Routes" w={${SW}} flex="col" gap={10}>${ORDER.map(k => routeCard(ROUTES[k], { selected: k === 'A' })).join('')}</Frame>
    `, { y: 360, gap: 12 })}
    ${homeIndicator()}
  `);
};

// R5: compare on the map: every route with a callout (time + barrier count), barrier pins, slope
// overlays. Tapping a callout selects that route; the card below follows the selection.
S.R5 = () => {
  const v = mapView({ s: 0.62, focus: [232, 455], at: [201, 382] });
  const A = ROUTES.A;
  return screen('R5 · Compare routes', `
    ${v.jsx}${allRoutes(v, 'A')}
    ${pin(v, ROUTES.C.kerb, { icon: 'mdi:wheelchair-accessibility', name: 'Pin/No kerb ramp' })}
    ${pin(v, [307, 752], { icon: 'mdi:trending-up', name: 'Pin/Steep 9%' })}
    ${pin(v, [200, 590], { icon: 'mdi:help', bg: 'evidence/unknown', name: 'Pin/Not surveyed' })}
    ${pin(v, [296, 300], { icon: 'mdi:grain', bg: 'grade/moderate', name: 'Pin/Gravel' })}
    ${ends(v)}
    ${callout(v, [70, 560], { title: '15 min', sub: A.callout, selected: true })}
    ${callout(v, [226, 536], { title: '12 min', sub: ROUTES.B.callout, issues: 2, w: 96 })}
    ${callout(v, [396, 706], { title: '14 min', sub: ROUTES.C.callout, issues: 2, w: 100 })}
    ${statusBar()}
    <Frame name="Back" ${abs(16, 58)}>${glassButton('mdi:chevron-left', { name: 'Back' })}</Frame>
    <Frame name="Slope key" ${abs(72, 64)} h={36} px={12} rounded={18} ${GLASS} flex="row" items="center" gap={10}>
      ${[['gentle', 'Under 5%'], ['moderate', '5–8%'], ['steep', 'Steeper']].map(([g, t]) => `<Frame name="${g}" flex="row" items="center" gap={4}><Frame name="swatch" w={14} h={5} rounded={3} bg=${c(`grade/${g}`)} />${T(t, 'caption', { name: 'label', col: 'label/secondary' })}</Frame>`).join('')}
    </Frame>
    ${sheet(`
      <Frame name="Summary" w={${SW}} flex="row" items="center" justify="between">
        <Frame name="text" flex="col" gap={2}>
          <Frame name="top" flex="row" items="center" gap={8}>${T(A.time, 'stat', { name: 'time', size: 24, lh: 28 })}${chip(A.badge[0], { icon: A.badge[2], h: 24, px: 8, size: 'captionStrong', name: 'badge' })}</Frame>
          ${T(`${A.arrive} · ${A.dist} · max ${A.maxSlope}`, 'subhead', { name: 'meta', col: 'label/secondary' })}
        </Frame>
        <Frame name="GO" w={76} h={56} rounded={16} bg=${c('tint/green')} flex="row" items="center" justify="center">${T('GO', 'headline', { name: 'label', col: 'label/inverse', size: 19 })}</Frame>
      </Frame>
      ${gradeStrip(A.strip, SW, 8)}
      <Frame name="facts" w={${SW}} flex="row" gap={14}>
        <Frame name="f1" flex="row" items="center" gap={4}>${I('mdi:check-circle', 15, 'grade/gentle')}${T('No barriers', 'footnoteStrong', { name: 'label', col: 'grade/gentle' })}</Frame>
        <Frame name="f2" flex="row" items="center" gap={4}>${I('mdi:shield-check', 15, 'evidence/observed')}${T('94% surveyed', 'footnoteStrong', { name: 'label', col: 'evidence/observed' })}</Frame>
        <Frame name="f3" flex="row" items="center" gap={4}>${I('mdi:road-variant', 15, 'label/secondary')}${T('3 crossings', 'footnoteStrong', { name: 'label', col: 'label/secondary' })}</Frame>
      </Frame>
    `, { y: H - 206, gap: 12 })}
    ${homeIndicator()}
  `);
};

// R6: route detail. Slope first (the question people ask), then how sure we are, surface, issues.
S.R6 = () => {
  const A = ROUTES.A;
  const tile = (label, value, sub, col = 'label/primary') =>
    `<Frame name="Stat/${label}" w={${(SW - 24) / 4}} flex="col" gap={1}>${T(label, 'caption', { name: 'label', col: 'label/secondary' })}${T(value, 'headline', { name: 'value', col })}${sub ? T(sub, 'caption2', { name: 'sub', col: 'label/tertiary' }) : ''}</Frame>`;
  // slope profile: percent grade along the route, one bar per ~40 m
  const grades = [1.2, 2.0, 2.8, 3.4, 4.2, 3.9, 3.1, 2.2, 1.0, 0.6, 0.8, 1.5, 2.6, 3.0, 2.4, 1.8, 1.1, 0.9, 1.6, 2.3, 3.2, 3.8, 3.5, 2.7, 1.9, 1.2, 0.7];
  const CH = 96, maxPct = 10, bw = Math.floor((SW - 28 - 2 * (grades.length - 1)) / grades.length);
  const bar = g => `<Frame name="${g}%" w={${bw}} h={${Math.max(4, Math.round((g / maxPct) * CH))}} rounded={2} bg=${c(g < 5 ? 'grade/gentle' : g <= 8.33 ? 'grade/moderate' : 'grade/steep')} />`;
  const limitY = CH - Math.round((5 / maxPct) * CH);
  const stack = (name, parts, width = SW - 28) =>
    `<Frame name="${name}" w={${width}} h={10} rounded={5} flex="row" gap={2} overflow="hidden">${parts.map(([tok, f]) => `<Frame name="${tok}" w={${Math.round((width - 2 * (parts.length - 1)) * f)}} h={10} bg=${c(tok)} />`).join('')}</Frame>`;
  const key = (tok, label, value) => `<Frame name="Key/${label}" flex="row" items="center" gap={6}><Frame name="swatch" w={10} h={10} rounded={5} bg=${c(tok)} />${T(label, 'footnote', { name: 'label', col: 'label/secondary' })}${T(value, 'footnoteStrong', { name: 'value' })}</Frame>`;
  const card = (name, inner) => `<Frame name="${name}" w={${SW}} rounded={18} bg=${c('bg/card')} flex="col" gap={10} p={14}>${inner}</Frame>`;
  const issue = (icon, tint, title, sub) => `<Frame name="Issue/${title}" w={${SW - 28}} flex="row" items="start" gap={10}>
      <Frame name="tile" w={28} h={28} rounded={14} bg=${c(`${tint}Soft`)} flex="row" items="center" justify="center">${I(icon, 16, tint)}</Frame>
      <Frame name="text" flex="col" gap={1}>${T(title, 'subheadStrong', { name: 'title' })}${T(sub, 'footnote', { name: 'subtitle', col: 'label/secondary', width: SW - 28 - 38 })}</Frame>
    </Frame>`;
  return screen('R6 · Route detail', `
    <Frame name="map image" ${abs(0, 0)} w={${W}} h={120} bg="#F4F1EA" />
    ${statusBar()}
    ${sheet(`
      ${sheetHeader(A.name, { sub: `${A.badge[0]} · ${A.time} · ${A.dist}` })}
      <Frame name="Stats" w={${SW}} flex="row" gap={8}>${tile('Max slope', A.maxSlope, 'under your 5%', 'grade/gentle')}${tile('Climb', '↗ 14 m', '↘ 6 m')}${tile('Surveyed', A.surveyed, 'by photo')}${tile('Crossings', '3', 'all ramped')}</Frame>
      ${card('Slope', `
        <Frame name="head" w={${SW - 28}} flex="row" justify="between" items="center">${T('Slope along the route', 'headline', { name: 'title' })}${T('from elevation model', 'caption', { name: 'source', col: 'label/tertiary' })}</Frame>
        <Frame name="chart" w={${SW - 28}} h={${CH}}>
          <Frame name="bars" ${abs(0, 0)} w={${SW - 28}} h={${CH}} flex="row" gap={2} items="end">${grades.map(bar).join('')}</Frame>
          ${line([[0, limitY], [SW - 28, limitY]], { stroke: c('label/secondary'), width: 1, name: 'your limit 5%', dash: '4, 4' })}
          ${T('Your limit 5%', 'caption2', { name: 'limit label', col: 'label/secondary', abs: [SW - 28 - 74, limitY - 16] })}
        </Frame>
        <Frame name="axis" w={${SW - 28}} flex="row" justify="between">${['Start', '500 m', '1.1 km'].map(t => T(t, 'caption', { name: t, col: 'label/tertiary' })).join('')}</Frame>
        <Frame name="legend" flex="row" gap={14}>${key('grade/gentle', 'Gentle', '1.1 km')}${key('grade/moderate', 'Moderate', '0 m')}${key('grade/steep', 'Steep', '0 m')}</Frame>
      `)}
      ${card('Evidence', `
        <Frame name="head" w={${SW - 28}} flex="row" justify="between" items="center">${T('How sure we are', 'headline', { name: 'title' })}${T('Photos 2024–25', 'caption', { name: 'age', col: 'label/tertiary' })}</Frame>
        ${stack('Evidence bar', [['evidence/observed', 0.82], ['evidence/uncertain', 0.12], ['evidence/unknown', 0.06]])}
        <Frame name="legend" flex="row" gap={14}>${key('evidence/observed', 'Seen', '82%')}${key('evidence/uncertain', 'Unclear', '12%')}${key('evidence/unknown', 'Unknown', '6%')}</Frame>
      `)}
      ${card('Along the way', `
        ${T('Along the way', 'headline', { name: 'title' })}
        ${issue('mdi:information', 'grade/moderate', 'Driveway dips', 'Elizabeth St near Bathurst St · footpath dips about 10 m')}
        ${issue('mdi:check-circle', 'grade/gentle', '3 crossings with kerb ramps', 'Park St, College St and Prince Albert Rd')}
      `)}
    `, { y: 64, inset: 0, gap: 12 })}
  `);
};

// R7: one barrier, explained. The photo is the evidence; the action is to route around it.
S.R7 = () => {
  const v = mapView({ s: 1.7, focus: ROUTES.C.kerb, at: [201, 236] });
  const fact = (label, value) => `<Frame name="Fact/${label}" w={${SW - 28}} flex="row" justify="between" py={9}>${T(label, 'subhead', { name: 'label', col: 'label/secondary' })}${T(value, 'subheadStrong', { name: 'value' })}</Frame>`;
  return screen('R7 · Barrier', `
    ${v.jsx}${routeLine(v, ROUTES.C.pts, { selected: true, name: 'Route C (selected)' })}
    ${pin(v, ROUTES.C.kerb, { icon: 'mdi:wheelchair-accessibility', size: 40, name: 'Pin/No kerb ramp' })}
    ${statusBar()}
    ${sheet(`
      ${sheetHeader('No kerb ramp', { sub: 'Crossing Bathurst St · College St, east side' })}
      <Frame name="Severity" w={${SW}} rounded={14} bg=${c('grade/steepSoft')} flex="row" items="center" gap={10} p={12}>${I('mdi:alert', 20, 'grade/steep')}${T('Raised kerb on both sides. Likely impassable in a wheelchair.', 'subheadStrong', { name: 'text', col: 'grade/steep', width: SW - 54 })}</Frame>
      <Frame name="Survey photo" w={${SW}} h={150} rounded={16} bg="#D9D4C8" flex="col" items="center" justify="center" gap={6}>
        ${I('mdi:image-outline', 30, 'label/secondary')}${T('Survey photo goes here', 'footnoteStrong', { name: 'placeholder', col: 'label/secondary' })}
      </Frame>
      <Frame name="Facts" w={${SW}} rounded={16} bg=${c('bg/card')} flex="col" px={14}>
        ${fact('Kerb', 'Unmodified, no ramp')}${divider(SW - 28)}${fact('Tactile paving', 'Absent')}${divider(SW - 28)}${fact('Seen', '2 photos · Mar 2025')}
      </Frame>
      <Frame name="Actions" w={${SW}} flex="row" gap={8}>
        <Frame name="Avoid" grow={1} h={50} rounded={25} bg=${c('tint/blue')} flex="row" items="center" justify="center" gap={6}>${I('mdi:map-marker-path', 18, 'label/inverse')}${T('Avoid this crossing', 'headline', { name: 'label', col: 'label/inverse' })}</Frame>
        <Frame name="Report" w={120} h={50} rounded={25} bg=${c('tint/blueSoft')} flex="row" items="center" justify="center" gap={6}>${I('mdi:flag-outline', 18, 'tint/blue')}${T('It changed', 'headline', { name: 'label', col: 'tint/blue' })}</Frame>
      </Frame>
    `, { y: 330, gap: 12 })}
    ${homeIndicator()}
  `);
};

// R8: walking. The banner carries the turn and the next slope; hazards get a card before you reach them.
S.R8 = () => {
  const v = mapView({ s: 1.9, focus: [139, 600], at: [201, 610] });
  const done = [START, [139, 640]], ahead = [[139, 640], [138, 474], [308, 474], [304, 118]];
  return screen('R8 · Walking', `
    ${v.jsx}
    ${line(done.map(v.p), { stroke: c('route/altEdge'), width: 12, name: 'walked', opacity: 0.6 })}
    ${routeLine(v, ahead, { selected: true, name: 'Route ahead', width: 12 })}
    ${puck(v, [139, 640], { heading: true })}
    ${pin(v, [139, 596], { icon: 'mdi:information', bg: 'grade/moderate', name: 'Pin/Driveway dip' })}
    ${statusBar()}
    <Frame name="Turn banner" ${abs(10, 56)} w={${W - 20}} rounded={30} bg="#1C1C1EEB" shadow="0 10 30 #00000040" flex="col" gap={10} p={18}>
      <Frame name="turn" flex="row" items="center" gap={14}>
        ${I('mdi:arrow-right-top', 46, 'label/inverse')}
        <Frame name="text" flex="col">${T('120 m', 'title1', { name: 'distance', col: 'label/inverse' })}${T('Turn right onto Park St', 'title3', { name: 'instruction', col: 'label/inverse', weight: 500 })}</Frame>
      </Frame>
      <Frame name="then" flex="row" items="center" gap={8} px={10} py={6} rounded={14} bg="#FFFFFF1A">${I('mdi:trending-up', 16, 'grade/gentle')}${T('Then gentle climb · 3% for 80 m', 'footnoteStrong', { name: 'slope', col: 'label/inverse' })}</Frame>
    </Frame>
    <Frame name="Hazard ahead" ${abs(16, 236)} w={${CW}} rounded={22} ${GLASS_STRONG} flex="row" items="center" gap={12} p={12}>
      <Frame name="tile" w={40} h={40} rounded={20} bg=${c('grade/moderateSoft')} flex="row" items="center" justify="center">${I('mdi:information', 22, 'grade/moderate')}</Frame>
      <Frame name="text" flex="col" grow={1}>${T('Driveway dip in 40 m', 'headline', { name: 'title' })}${T('Keep left, where the footpath stays level', 'footnote', { name: 'subtitle', col: 'label/secondary' })}</Frame>
    </Frame>
    ${mapControls(['mdi:navigation', 'mdi:volume-high'], W - 64, 312)}
    <Frame name="Trip" ${abs(8, H - 150)} w={${W - 16}} h={142} rounded={38} ${GLASS_STRONG} flex="col" gap={12} pt={18} px={20}>
      <Frame name="row" w={${W - 56}} flex="row" items="center" justify="between">
        <Frame name="eta" flex="col">${T('9:56', 'title1', { name: 'arrival' })}${T('arrival', 'caption', { name: 'label', col: 'label/secondary' })}</Frame>
        <Frame name="time" flex="col" items="center">${T('12', 'title1', { name: 'minutes' })}${T('min', 'caption', { name: 'label', col: 'label/secondary' })}</Frame>
        <Frame name="dist" flex="col" items="center">${T('0.9', 'title1', { name: 'km' })}${T('km', 'caption', { name: 'label', col: 'label/secondary' })}</Frame>
        <Frame name="End" w={84} h={50} rounded={25} bg=${c('tint/red')} flex="row" items="center" justify="center">${T('End', 'headline', { name: 'label', col: 'label/inverse' })}</Frame>
      </Frame>
      ${gradeStrip([['gentle', 1]], W - 56, 6, 'Slope ahead')}
    </Frame>
    ${homeIndicator()}
  `);
};

// R9: the mobility profile. Everything else reads from it: avoid rules, slope limit, pace.
S.R9 = () => {
  const mode = (icon, label, on = false) =>
    `<Frame name="Mode/${label}" w={${(SW - 16) / 3}} h={84} rounded={16} bg=${c(on ? 'tint/blueSoft' : 'bg/card')} ${on ? `stroke=${c('tint/blue')} strokeWidth={2}` : ''} flex="col" items="center" justify="center" gap={6}>${I(icon, 28, on ? 'tint/blue' : 'label/primary')}${T(label, 'footnoteStrong', { name: 'label', col: on ? 'tint/blue' : 'label/primary', align: 'center', width: (SW - 16) / 3 - 12 })}</Frame>`;
  const toggle = (title, sub, on) => `<Frame name="Avoid/${title}" w={${SW - 28}} flex="row" items="center" gap={12} py={10}>
      <Frame name="text" flex="col" grow={1}>${T(title, 'body', { name: 'title' })}${sub ? T(sub, 'footnote', { name: 'subtitle', col: 'label/secondary', width: SW - 28 - 76 }) : ''}</Frame>
      <Frame name="switch" w={64} h={28} rounded={14} bg=${c(on ? 'tint/green' : 'bg/fill')} flex="row" items="center" ${on ? 'justify="end"' : ''} px={2}><Frame name="knob" w={38} h={24} rounded={12} bg="#FFFFFF" shadow="0 2 4 #00000026" /></Frame>
    </Frame>`;
  const TW = SW - 28;
  const at = pct => Math.round((pct / 12) * TW);
  return screen('R9 · Mobility profile', `
    <Frame name="map image" ${abs(0, 0)} w={${W}} h={${H}} bg="#F4F1EA" />
    <Frame name="Dim" ${abs(0, 0)} w={${W}} h={${H}} bg=${c('bg/scrim')} />
    ${statusBar()}
    ${sheet(`
      ${sheetHeader('Your mobility profile', { sub: 'Routes, times and warnings follow this' })}
      ${T('How do you get around?', 'footnoteStrong', { name: 'section', col: 'label/secondary', width: SW })}
      <Frame name="Modes" w={${SW}} flex="col" gap={8}>
        <Frame name="row 1" flex="row" gap={8}>${mode('mdi:wheelchair', 'Manual wheelchair', true)}${mode('mdi:human-wheelchair', 'Power wheelchair')}${mode('mdi:scooter', 'Scooter')}</Frame>
        <Frame name="row 2" flex="row" gap={8}>${mode('mdi:human-walker', 'Walker or cane')}${mode('mdi:baby-carriage', 'Pram')}${mode('mdi:walk', 'On foot')}</Frame>
      </Frame>
      <Frame name="Slope limit" w={${SW}} rounded={18} bg=${c('bg/card')} flex="col" gap={10} p={14}>
        <Frame name="head" w={${TW}} flex="row" justify="between" items="center">${T('Steepest slope', 'headline', { name: 'title' })}${T('5% · 1 in 20', 'headline', { name: 'value', col: 'tint/blue' })}</Frame>
        <Frame name="slider" w={${TW}} h={28}>
          <Frame name="track" ${abs(0, 11)} w={${TW}} h={6} rounded={3} flex="row" gap={2} overflow="hidden">
            <Frame name="gentle" w={${at(5) - 1}} h={6} bg=${c('grade/gentle')} /><Frame name="moderate" w={${at(8.33) - at(5) - 2}} h={6} bg=${c('grade/moderate')} /><Frame name="steep" grow={1} h={6} bg=${c('grade/steep')} />
          </Frame>
          <Frame name="thumb" ${abs(at(5) - 14, 0)} w={28} h={28} rounded={14} bg="#FFFFFF" shadow="0 2 8 #00000040" />
        </Frame>
        ${T('Moderate stretches (5–8.3%) show as warnings. Steeper ones are avoided.', 'footnote', { name: 'help', col: 'label/secondary', width: TW })}
      </Frame>
      <Frame name="Avoid" w={${SW}} rounded={18} bg=${c('bg/card')} flex="col" px={14} py={2}>
        ${toggle('Steps', '', true)}${divider(TW)}${toggle('Kerbs without a ramp', '', true)}${divider(TW)}${toggle('Gravel and cobblestones', '', true)}${divider(TW)}${toggle('Paths nobody has surveyed', 'Off: use them, marked as unknown', false)}
      </Frame>
    `, { y: 58, inset: 0, gap: 12 })}
  `);
};

// ── Build ───────────────────────────────────────────────────────────────────────────────────────
const LAYOUT = [
  // [id, x, y]  Play row, then the Routes flow left to right
  ['P1', 0, 0],
  ['R1', 0, 1100], ['R2', 482, 1100], ['R3', 964, 1100], ['R4', 1446, 1100], ['R5', 1928, 1100],
  ['R6', 2410, 1100], ['R7', 2892, 1100], ['R8', 3374, 1100], ['R9', 3856, 1100],
];
if (process.argv[1]?.endsWith('screens.mjs')) {
const want = process.argv.slice(2);
const op = await connect();
try {
  const page = await op.page('Screens');
  for (const [id, x, y] of LAYOUT) {
    if (want.length && !want.includes(id)) continue;
    const jsx = S[id]();
    const name = jsx.match(/name="([^"]+)"/)[1];
    for (const old of await op.topLevel(page, name)) await op.call('delete_nodes', { ids: [old.id] }, page);
    const r = await op.render(page, jsx, { x, y });
    if (r.warnings?.length) console.warn(id, [...new Set(r.warnings)].slice(0, 6));
    // map art and game art go in as image fills (FILL keeps the map's scale exact)
    for (const n of await op.within(r.id, `//*[@name='map image']`, page))
      await op.call('set_image_fill', { id: n.id, image_path: MAP.img, scale_mode: 'FILL' }, page);
    for (const n of await op.within(r.id, `//*[@name='game image']`, page))
      await op.call('set_image_fill', { id: n.id, image_path: `${ASSET}/game-hyde-park.png`, scale_mode: 'FILL' }, page);
    await op.exportPng(r.id, `${OUT}/${id}.png`, page, { scale: 2 });
    console.log(`${id} ${name} → ${OUT}/${id}.png`);
  }
} finally {
  await op.close();
}
}
