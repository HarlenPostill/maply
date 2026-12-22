// Shared design language for the Maply redesign: tokens, the iOS type ramp, and JSX helpers for the
// pieces every screen uses (status bar, Liquid Glass, tab bar, sheets, maps and route lines).
// Colours are bound to the "Color" variables (c('tint/blue')), never raw hex, except map art.
import { connect, tokens } from '../tools/opclient.mjs';
import { resolve, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
export { connect };

export const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '../..');
export const ASSET = `${ROOT}/design/assets`;
export const OUT = `${ROOT}/design/exports`;
export const { c, hex } = tokens();

// Phone: iPhone 17 Pro, 402 x 874 pt
export const W = 402, H = 874, PX = 16;
export const SF = 'SF Pro';
export const SFR = 'SF Pro Rounded'; // the game's chrome (matches the current app's .rounded design)

// iOS 26 text styles (Dynamic Type "Large")
export const TYPE = {
  largeTitle: { size: 34, w: 700, lh: 41, ls: 0.4 },
  title1: { size: 28, w: 700, lh: 34, ls: 0.38 },
  title2: { size: 22, w: 700, lh: 28, ls: -0.26 },
  title3: { size: 20, w: 600, lh: 25, ls: -0.45 },
  headline: { size: 17, w: 600, lh: 22, ls: -0.43 },
  body: { size: 17, w: 400, lh: 22, ls: -0.43 },
  callout: { size: 16, w: 400, lh: 21, ls: -0.31 },
  subhead: { size: 15, w: 400, lh: 20, ls: -0.23 },
  subheadStrong: { size: 15, w: 600, lh: 20, ls: -0.23 },
  footnote: { size: 13, w: 400, lh: 18, ls: -0.08 },
  footnoteStrong: { size: 13, w: 600, lh: 18, ls: -0.08 },
  caption: { size: 12, w: 400, lh: 16, ls: 0 },
  captionStrong: { size: 12, w: 600, lh: 16, ls: 0 },
  caption2: { size: 11, w: 500, lh: 13, ls: 0.06 },
  stat: { size: 28, w: 700, lh: 32, ls: 0.2 }, // big numbers on route cards
};

const esc = s => String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
  .replace(/\{/g, '&#123;').replace(/\}/g, '&#125;').replace(/\n/g, '{"\\n"}');

/** Text in an iOS style. o: name, width, col (token), size, weight, align, font, abs [x,y], lh */
export const T = (s, style = 'body', o = {}) => {
  const t = { ...TYPE[style], ...(o.size && { size: o.size }), ...(o.weight && { w: o.weight }), ...(o.lh && { lh: o.lh }) };
  const col = o.hex ? `"${o.hex}"` : c(o.col ?? 'label/primary');
  const pos = o.abs ? ` position="absolute" x={${o.abs[0]}} y={${o.abs[1]}}` : '';
  return `<Text name="${o.name ?? s.toString().slice(0, 28).replace(/"/g, '')}"${pos}${o.width ? ` w={${o.width}}` : ''} font="${o.font ?? SF}" weight={${t.w}} size={${t.size}} lineHeight={${t.lh}}${t.ls ? ` letterSpacing={${t.ls}}` : ''} color=${col}${o.align ? ` textAlign="${o.align}"` : ''}${o.extra ?? ''}>${esc(s)}</Text>`;
};
export const I = (name, size = 20, col = 'label/primary', o = {}) =>
  `<Icon name="${name}" size={${size}} color=${o.hex ? `"${o.hex}"` : c(col)} />`;
const abs = (x, y) => `position="absolute" x={${x}} y={${y}}`;
export { abs };

// ── Materials ───────────────────────────────────────────────────────────────────────────────────
// Liquid Glass on the canvas: translucent white, a bright rim and a soft shadow. In code this is
// .glassEffect() / .buttonStyle(.glass); the canvas can't refract, so this is the reference look.
export const GLASS = `bg=${c('bg/glass')} stroke=${c('line/glassEdge')} strokeWidth={1} shadow="0 8 28 #0000001F"`;
export const GLASS_STRONG = `bg=${c('bg/glassStrong')} stroke=${c('line/glassEdge')} strokeWidth={1} shadow="0 10 32 #00000024"`;
export const CARD = `bg=${c('bg/card')} rounded={18}`;

// ── System chrome ───────────────────────────────────────────────────────────────────────────────
export const statusBar = (dark = false) => {
  const col = dark ? 'label/inverse' : 'label/primary';
  return `<Frame name="Status bar" ${abs(0, 0)} w={${W}} h={54} flex="row" items="center" justify="between" px={36} pt={8}>
    ${T('9:41', 'headline', { name: 'time', col, size: 17 })}
    <Frame name="Dynamic Island" w={124} h={36} rounded={18} bg="#000000" />
    <Frame name="levels" flex="row" gap={5} items="center">${I('mdi:signal-cellular-3', 17, col)}${I('mdi:wifi', 17, col)}${I('mdi:battery', 22, col)}</Frame>
  </Frame>`;
};
export const homeIndicator = (dark = false) =>
  `<Frame name="Home indicator" ${abs((W - 140) / 2, H - 13)} w={140} h={5} rounded={3} bg=${dark ? c('label/inverse') : c('label/primary')} />`;

/** Native iOS 26 tab bar: a glass capsule of tabs and a separate search tab (Tab(role: .search)).
 *  mode 'tabs': both tabs shown; 'search': the tabs collapse to the active tab's circle and the
 *  search tab expands into the field. */
export const TABS = [['Play', 'mdi:sparkles'], ['Routes', 'mdi:map-marker-path']];
export const tabBar = ({ active = 'Routes', mode = 'tabs', query = '', y = H - 21 - 62 } = {}) => {
  if (mode === 'search') {
    const [, ic] = TABS.find(t => t[0] === active);
    return `<Frame name="Tab bar (search)" ${abs(16, y)} w={${W - 32}} h={56} flex="row" gap={10} items="center">
      <Frame name="collapsed tabs" w={56} h={56} rounded={28} ${GLASS} flex="row" items="center" justify="center">${I(ic, 24, 'tint/blue')}</Frame>
      <Frame name="search field" w={${W - 32 - 66}} h={56} rounded={28} ${GLASS_STRONG} flex="row" items="center" gap={8} px={18}>
        ${I('mdi:magnify', 22, 'label/secondary')}
        <Frame name="query" grow={1} flex="row" items="center">${T(query || 'Search places', 'body', { name: 'query', col: query ? 'label/primary' : 'label/secondary' })}<Frame name="caret" w={2} h={22} rounded={1} bg=${c('tint/blue')} /></Frame>
        ${query ? `<Frame name="clear" w={20} h={20} rounded={10} bg=${c('label/tertiary')} flex="row" items="center" justify="center">${I('mdi:close', 13, 'label/inverse')}</Frame>` : I('mdi:microphone', 22, 'label/secondary')}
      </Frame>
    </Frame>`;
  }
  const tab = ([name, ic]) => {
    const on = name === active;
    return `<Frame name="Tab/${name}" w={96} h={54} rounded={27} ${on ? `bg=${c('bg/fill')}` : ''} flex="col" items="center" justify="center" gap={1}>
      ${I(ic, 26, on ? 'tint/blue' : 'label/primary')}${T(name, 'caption2', { name: 'label', col: on ? 'tint/blue' : 'label/primary', size: 10, weight: 600 })}
    </Frame>`;
  };
  return `<Frame name="Tab bar" ${abs(16, y)} w={${W - 32}} h={62} flex="row" items="center" justify="between">
    <Frame name="tabs" h={62} rounded={31} ${GLASS} flex="row" items="center" gap={0} px={4}>${TABS.map(tab).join('')}</Frame>
    <Frame name="Tab/Search" w={62} h={62} rounded={31} ${GLASS} flex="row" items="center" justify="center">${I('mdi:magnify', 26)}</Frame>
  </Frame>`;
};

/** tabViewBottomAccessory: the glass bar iOS 26 floats above the tab bar (Music's now playing). */
export const accessory = (inner, y = H - 21 - 62 - 8 - 52) =>
  `<Frame name="Bottom accessory" ${abs(16, y)} w={${W - 32}} h={52} rounded={26} ${GLASS} flex="row" items="center" gap={10} px={8} pr={16}>${inner}</Frame>`;

export const glassButton = (icon, { size = 48, x, y, name, col = 'label/primary' } = {}) =>
  `<Frame name="${name ?? `Glass button/${icon.split(':')[1]}`}" ${x != null ? abs(x, y) : ''} w={${size}} h={${size}} rounded={${size / 2}} ${GLASS} flex="row" items="center" justify="center">${I(icon, Math.round(size * 0.46), col)}</Frame>`;

/** A vertical stack of glass map controls, Apple Maps style (top right). */
export const mapControls = (icons, x = W - 16 - 48, y = 62) =>
  `<Frame name="Map controls" ${abs(x, y)} w={48} flex="col" rounded={24} ${GLASS}>${icons
    .map((ic, i) => `<Frame name="${ic.split(':')[1]}" w={48} h={48} flex="row" items="center" justify="center">${I(ic, 22, i === 0 && ic.includes('navigation') ? 'tint/blue' : 'label/primary')}</Frame>${i < icons.length - 1 ? `<Frame name="divider" w={32} h={1} bg=${c('line/separator')} />` : ''}`)
    .join('')}</Frame>`;

export const grabber = () => `<Frame name="Grabber" w={36} h={5} rounded={3} bg=${c('label/tertiary')} />`;

/** iOS 26 sheet: inset glass with large corners at medium detent, edge to edge at large. */
export const sheet = (inner, { y, h = H - y, inset = 8, name = 'Sheet', pad = 16, gap = 14 } = {}) =>
  `<Frame name="${name}" ${abs(inset, y)} w={${W - inset * 2}} h={${h - (inset ? inset : 0)}} rounded={${inset ? 38 : 34}} ${GLASS_STRONG} flex="col" items="center" gap={${gap}} pt={6} px={${pad}} overflow="hidden">
    ${grabber()}${inner}
  </Frame>`;
export const sheetHeader = (title, { close = true, sub, width = W - 16 - 32 } = {}) =>
  `<Frame name="Sheet header" w={${width}} flex="row" items="start" justify="between">
    <Frame name="titles" flex="col" gap={2} w={${width - 52}}>${T(title, 'title2', { name: 'title', width: width - 52 })}${sub ? T(sub, 'subhead', { name: 'subtitle', col: 'label/secondary', width: width - 52 }) : ''}</Frame>
    ${close ? `<Frame name="close" w={36} h={36} rounded={18} bg=${c('bg/fill')} flex="row" items="center" justify="center">${I('mdi:close', 20, 'label/secondary')}</Frame>` : ''}
  </Frame>`;

// ── Map ─────────────────────────────────────────────────────────────────────────────────────────
// The base map image is MAP.w x MAP.h points; base coords (the full-screen view) sit at MAP.ox/oy.
export const MAP = { w: 1000, h: 1300, ox: 300, oy: 220, img: `${ASSET}/map-hyde-park.png` };

/** A map view: scale s, with base point `focus` drawn at screen point `at`. Returns { jsx, p } where
 *  p([x,y]) maps base coords to the view, for routes and pins drawn on top. */
export function mapView({ s = 1, focus = [201, 437], at = [201, 437], h = H, name = 'Map' } = {}) {
  const p = ([x, y]) => [at[0] + (x - focus[0]) * s, at[1] + (y - focus[1]) * s];
  const [ix, iy] = p([-MAP.ox, -MAP.oy]);
  const jsx = `<Frame name="map image" ${abs(+ix.toFixed(1), +iy.toFixed(1))} w={${+(MAP.w * s).toFixed(1)}} h={${+(MAP.h * s).toFixed(1)}} bg="#F4F1EA" />`;
  return { jsx, p, s, name, h };
}

/** A polyline as a Vector layer in view coords. */
export function line(points, { stroke, width = 8, name = 'line', dash, opacity } = {}) {
  const xs = points.map(q => q[0]), ys = points.map(q => q[1]);
  const pad = width;
  const x0 = Math.min(...xs) - pad, y0 = Math.min(...ys) - pad;
  const d = points.map((q, i) => `${i ? 'L' : 'M'}${+(q[0] - x0).toFixed(1)} ${+(q[1] - y0).toFixed(1)}`).join(' ');
  const w = Math.max(...xs) - x0 + pad, h = Math.max(...ys) - y0 + pad;
  return `<Vector name="${name}" ${abs(+x0.toFixed(1), +y0.toFixed(1))} w={${+w.toFixed(1)}} h={${+h.toFixed(1)}} d="${d}" stroke=${stroke} strokeWidth={${width}} strokeCap="round" strokeJoin="round"${dash ? ` dashPattern={[${dash}]}` : ''}${opacity != null ? ` opacity={${opacity}}` : ''} />`;
}

/** A route as Apple Maps draws it: a darker casing under a bright core. */
export function routeLine(view, base, { selected = true, name = 'Route', width } = {}) {
  const pts = base.map(view.p);
  const wd = width ?? (selected ? 9 : 7);
  return `<Frame name="${name}" ${abs(0, 0)} w={${W}} h={${view.h}}>
    ${line(pts, { stroke: c(selected ? 'route/selectedEdge' : 'route/altEdge'), width: wd + 3, name: 'casing' })}
    ${line(pts, { stroke: c(selected ? 'route/selected' : 'route/alt'), width: wd, name: 'core' })}
  </Frame>`;
}

/** Grade overlay on part of a route (moderate amber, steep red) drawn over the core. */
export const gradeSegment = (view, base, grade, width = 9) =>
  line(base.map(view.p), { stroke: c(`grade/${grade}`), width, name: `grade/${grade}` });

/** A round map pin with an icon (issue markers, start, destination). */
export const pin = (view, at, { icon = 'mdi:alert', bg = 'grade/steep', size = 28, name = 'Pin', fg = 'label/inverse' } = {}) => {
  const [x, y] = view.p(at);
  return `<Frame name="${name}" ${abs(+(x - size / 2).toFixed(1), +(y - size / 2).toFixed(1))} w={${size}} h={${size}} rounded={${size / 2}} bg=${c(bg)} stroke="#FFFFFF" strokeWidth={2.5} shadow="0 2 6 #00000040" flex="row" items="center" justify="center">${I(icon, Math.round(size * 0.55), fg)}</Frame>`;
};
/** The user's location puck. */
export const puck = (view, at, { heading = false } = {}) => {
  const [x, y] = view.p(at);
  return `<Frame name="My location" ${abs(+(x - 22).toFixed(1), +(y - 22).toFixed(1))} w={44} h={44} rounded={22} bg="#0A7AFF26" flex="row" items="center" justify="center">
    <Frame name="dot" w={20} h={20} rounded={10} bg=${c('tint/blue')} stroke="#FFFFFF" strokeWidth={3} shadow="0 1 4 #00000040" flex="row" items="center" justify="center">${heading ? I('mdi:navigation', 11, 'label/inverse') : ''}</Frame>
  </Frame>`;
};
/** A destination pin (Apple Maps balloon). */
export const destPin = (view, at, { icon = 'mdi:church', label } = {}) => {
  const [x, y] = view.p(at);
  return `<Frame name="Destination" ${abs(+(x - 60).toFixed(1), +(y - 44).toFixed(1))} w={120} flex="col" items="center" gap={2}>
    <Frame name="balloon" w={36} h={36} rounded={18} bg=${c('tint/red')} stroke="#FFFFFF" strokeWidth={2.5} shadow="0 2 8 #00000040" flex="row" items="center" justify="center">${I(icon, 20, 'label/inverse')}</Frame>
    <Frame name="stem" w={3} h={8} bg=${c('tint/red')} />
    ${label ? T(label, 'caption2', { name: 'label', align: 'center', width: 120, weight: 700, size: 11 }) : ''}
  </Frame>`;
};
/** Google Maps-style route callout: a glass chip anchored on a route. */
export const callout = (view, at, { title, sub, selected = false, issues = 0, w = 112 } = {}) => {
  const [x, y] = view.p(at);
  const fg = selected ? 'label/inverse' : 'label/primary';
  return `<Frame name="Callout/${title}" ${abs(+(x - w / 2).toFixed(1), +(y - 24).toFixed(1))} w={${w}} flex="col" gap={0} px={10} py={6} rounded={12} ${selected ? `bg=${c('route/selected')} shadow="0 4 12 #0A7AFF55"` : GLASS_STRONG}>
    ${T(title, 'footnoteStrong', { name: 'time', col: fg })}
    <Frame name="sub" flex="row" items="center" gap={4}>${issues ? I('mdi:alert', 12, selected ? 'label/inverse' : 'grade/steep') : I('mdi:check-circle', 12, selected ? 'label/inverse' : 'grade/gentle')}${T(sub, 'caption2', { name: 'issues', col: fg })}</Frame>
  </Frame>`;
};

// ── Routing content ─────────────────────────────────────────────────────────────────────────────
export const GRADE = { gentle: 'Gentle', moderate: 'Moderate', steep: 'Steep', none: 'No data' };
export const GRADE_RANGE = { gentle: 'under 5%', moderate: '5–8.3%', steep: 'over 8.3%', none: 'not measured' };

/** A horizontal strip of grade segments: [[grade, fraction], ...] */
export const gradeStrip = (segs, width, h = 8, name = 'Slope strip') =>
  `<Frame name="${name}" w={${width}} h={${h}} rounded={${h / 2}} flex="row" gap={2} overflow="hidden">${segs
    .map(([g, f], i) => `<Frame name="${g}" w={${Math.max(3, Math.round((width - 2 * (segs.length - 1)) * f))}} h={${h}} bg=${c(`grade/${g}`)}${i === 0 ? ` roundedTL={${h / 2}} roundedBL={${h / 2}}` : ''}${i === segs.length - 1 ? ` roundedTR={${h / 2}} roundedBR={${h / 2}}` : ''} />`)
    .join('')}</Frame>`;

/** A small pill: text with an optional icon in a soft tint. */
export const chip = (text, { icon, tint = 'grade/gentle', soft = `${tint}Soft`, name, size = 'footnoteStrong', h = 26, px = 10 } = {}) =>
  `<Frame name="${name ?? `Chip/${text}`}" h={${h}} px={${px}} rounded={${h / 2}} bg=${c(soft)} flex="row" items="center" gap={4}>${icon ? I(icon, 14, tint) : ''}${T(text, size, { name: 'label', col: tint })}</Frame>`;
/** A neutral filter pill (Apple Maps "Avoid ⌄"). */
export const pill = (text, { icon, chevron = true, on = false, name } = {}) =>
  `<Frame name="${name ?? `Pill/${text}`}" h={34} px={12} rounded={17} ${on ? `bg=${c('tint/blueSoft')}` : `bg=${c('bg/card')}`} flex="row" items="center" gap={5}>${icon ? I(icon, 16, on ? 'tint/blue' : 'label/primary') : ''}${T(text, 'subheadStrong', { name: 'label', col: on ? 'tint/blue' : 'label/primary' })}${chevron ? I('mdi:chevron-down', 16, on ? 'tint/blue' : 'label/secondary') : ''}</Frame>`;

export const divider = (w, inset = 0) => `<Frame name="divider" w={${w}} h={1} flex="row"><Frame name="inset" w={${inset}} h={1} /><Frame name="rule" grow={1} h={1} bg=${c('line/separator')} /></Frame>`;

/** Row in a grouped list: leading icon tile, title/subtitle, trailing text or chevron. */
export const row = ({ icon, tile = 'tint/blue', title, sub, trail, chevron = true, width = W - 48, name, tileSoft } = {}) =>
  `<Frame name="${name ?? `Row/${title}`}" w={${width}} flex="row" items="center" gap={12} py={10}>
    ${icon ? `<Frame name="tile" w={34} h={34} rounded={17} bg=${c(tileSoft ?? tile)} flex="row" items="center" justify="center">${I(icon, 18, tileSoft ? tile : 'label/inverse')}</Frame>` : ''}
    <Frame name="text" flex="col" gap={1} grow={1}>${T(title, 'body', { name: 'title' })}${sub ? T(sub, 'subhead', { name: 'subtitle', col: 'label/secondary', width: width - 46 - 60 }) : ''}</Frame>
    ${trail ? T(trail, 'subhead', { name: 'trail', col: 'label/secondary' }) : ''}${chevron ? I('mdi:chevron-right', 20, 'label/tertiary') : ''}
  </Frame>`;

export const sleep = ms => new Promise(r => setTimeout(r, ms));

/** Page id, deleting top-level nodes with the given names so a script can be re-run. */
export async function freshPage(op, pageName, names = []) {
  const page = await op.page(pageName);
  const kids = (await op.call('get_page_tree', { depth: 1 }, page)).children ?? [];
  const del = kids.filter(n => names.includes(n.name)).map(n => n.id);
  if (del.length) await op.call('delete_nodes', { ids: del }, page);
  return page;
}
