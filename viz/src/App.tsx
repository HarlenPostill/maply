import { useEffect, useMemo, useRef, useState } from 'react';
import * as maplibregl from 'maplibre-gl';
import type { ExpressionSpecification, Map as MLMap } from 'maplibre-gl';
import 'maplibre-gl/dist/maplibre-gl.css';
import { AUTHORITY_STYLE, FAMILIES, FINISH_COLOURS, MATERIAL_COLOURS, STATE_STYLE, TEXTURE_COLOURS, YEAR_STOPS, pretty } from './palette';
import { Detail, type PhotoDetail } from './Detail';
import { StreetTable } from './StreetTable';

export type Summary = {
  snapshot_generated_at: string;
  materials: string[];
  states: string[];
  textures: string[];
  finishes: string[];
  shard_size: number;
  stretches: number;
  km: Record<string, number>;
  streets: Record<string, Record<string, number>>;
};

type Props = { s: number; m: number; y: number; p: number; t?: number; f?: number };
type Collection = { type: 'FeatureCollection'; features: { properties: Props; geometry: { coordinates: [number, number][] } }[] };
type Mode = 'material' | 'texture' | 'finish' | 'year';
type Stats = { material: number[]; texture: number[]; finish: number[]; year: Map<number, number>; state: number[]; total: number };

const MODES: { id: Mode; label: string; hint: string }[] = [
  { id: 'material', label: 'Material', hint: 'What the footpath surface is made of' },
  { id: 'texture', label: 'Texture', hint: 'Smooth to very rough, where the model recorded it' },
  { id: 'finish', label: 'Concrete finish', hint: 'Broom, exposed aggregate or stamped, concrete only' },
  { id: 'year', label: 'Imagery year', hint: 'When Street View captured the photo' },
];

const metres = (coords: [number, number][]) => {
  let total = 0;
  for (let i = 1; i < coords.length; i++) {
    const [ax, ay] = coords[i - 1], [bx, by] = coords[i];
    const kx = 111_320 * Math.cos((ay * Math.PI) / 180);
    total += Math.hypot((bx - ax) * kx, (by - ay) * 110_574);
  }
  return total;
};

function computeStats(data: Collection, summary: Summary): Stats {
  const stats: Stats = {
    material: summary.materials.map(() => 0), texture: summary.textures.map(() => 0),
    finish: summary.finishes.map(() => 0), year: new Map(), state: summary.states.map(() => 0), total: 0,
  };
  for (const f of data.features) {
    const km = metres(f.geometry.coordinates) / 1000, p = f.properties;
    stats.total += km;
    stats.state[p.s] += km;
    if (p.m >= 0) stats.material[p.m] += km;
    if (p.t !== undefined) stats.texture[p.t] += km;
    if (p.f !== undefined) stats.finish[p.f] += km;
    if (p.s !== 3) stats.year.set(p.y, (stats.year.get(p.y) ?? 0) + km);
  }
  return stats;
}

const km = (v: number) => (v >= 10 ? Math.round(v).toLocaleString('en-AU') : v >= 1 ? v.toFixed(1) : v.toFixed(2)) + ' km';

function colourExpression(mode: Mode, summary: Summary): ExpressionSpecification {
  const NONE = '#34333a';
  const indexMatch = (key: string, names: string[], colours: Record<string, string>): ExpressionSpecification => {
    const pairs = names.flatMap((name, i) => (colours[name] ? [i, colours[name]] : []));
    return ['match', ['coalesce', ['get', key], -1], ...pairs, NONE] as unknown as ExpressionSpecification;
  };
  if (mode === 'material') return indexMatch('m', summary.materials, MATERIAL_COLOURS);
  if (mode === 'texture') return indexMatch('t', summary.textures, TEXTURE_COLOURS);
  if (mode === 'finish') return indexMatch('f', summary.finishes, FINISH_COLOURS);
  return ['case', ['<', ['get', 'y'], 0], NONE,
    ['interpolate', ['linear'], ['get', 'y'], ...YEAR_STOPS.flat()]] as unknown as ExpressionSpecification;
}

export function App() {
  const container = useRef<HTMLDivElement>(null);
  const map = useRef<MLMap | null>(null);
  const [summary, setSummary] = useState<Summary | null>(null);
  const [data, setData] = useState<Collection | null>(null);
  const [ready, setReady] = useState(false);
  const [mode, setMode] = useState<Mode>('material');
  const [focus, setFocus] = useState<string | null>(null);
  const [overlays, setOverlays] = useState({ stairs: false, lifts: false, signals: false });
  const [reference, setReference] = useState(true);
  const [showGaps, setShowGaps] = useState(true);
  const [selected, setSelected] = useState<number | null>(null);
  const [detail, setDetail] = useState<PhotoDetail | null>(null);
  const [table, setTable] = useState(false);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    Promise.all([fetch('/data/summary.json').then((r) => r.json()), fetch('/data/stretches.geojson').then((r) => r.json())])
      .then(([s, d]) => { setSummary(s); setData(d); })
      .catch(() => setError('Could not load the map data. Run `npm run data` in viz/ first.'));
  }, []);

  const stats = useMemo(() => (data && summary ? computeStats(data, summary) : null), [data, summary]);

  // Build the map once data is here.
  useEffect(() => {
    if (!container.current || !data || !summary || map.current) return;
    const rarity = summary.materials.map((_, i) => i).sort((a, b) => (stats!.material[b] - stats!.material[a]));
    const sortKey = ['match', ['get', 'm'], ...rarity.flatMap((m, rank) => [m, rank]), 0] as unknown as ExpressionSpecification;
    const common = new Set(['concrete', 'asphalt', 'concrete_pavers', 'pavers_unspecified'].map((m) => summary.materials.indexOf(m)));
    const rare: ExpressionSpecification = ['!', ['in', ['get', 'm'], ['literal', [...common]]]];
    const width = (base: number[]): ExpressionSpecification => ['interpolate', ['exponential', 1.6], ['zoom'],
      11, ['case', rare, base[0] * 2.4, base[0]], 13, ['case', rare, base[1] * 2, base[1]], 15, ['case', rare, base[2] * 1.5, base[2]],
      17, base[3], 19.5, base[4]] as unknown as ExpressionSpecification;

    const m = new maplibregl.Map({
      container: container.current,
      bounds: [[151.17, -33.925], [151.235, -33.852]],
      fitBoundsOptions: { padding: { top: 24, bottom: 24, right: 24, left: window.innerWidth > 720 ? 380 : 24 } },
      minZoom: 11,
      maxZoom: 20,
      maxBounds: [[150.95, -34.05], [151.45, -33.72]],
      attributionControl: { compact: true },
      style: {
        version: 8,
        glyphs: 'https://tiles.openfreemap.org/fonts/{fontstack}/{range}.pbf',
        sources: {
          omt: { type: 'vector', url: 'https://tiles.openfreemap.org/planet', attribution: '<a href="https://openfreemap.org">OpenFreeMap</a> © <a href="https://www.openstreetmap.org/copyright">OpenStreetMap</a>' },
          stretches: { type: 'geojson', data: data as never, attribution: 'Maply survey · Street View imagery labelled by a vision model' },
          authority: { type: 'geojson', data: '/data/authority.geojson', attribution: '© City of Sydney, © Transport for NSW (CC BY 4.0)' },
        },
        layers: [
          { id: 'background', type: 'background', paint: { 'background-color': '#131217' } },
          { id: 'water', type: 'fill', source: 'omt', 'source-layer': 'water', paint: { 'fill-color': '#18212c' } },
          { id: 'park', type: 'fill', source: 'omt', 'source-layer': 'park', paint: { 'fill-color': '#172019', 'fill-opacity': 0.7 } },
          { id: 'building', type: 'fill', source: 'omt', 'source-layer': 'building', minzoom: 14, paint: { 'fill-color': '#1d1c23', 'fill-outline-color': '#25242c' } },
          { id: 'gaps', type: 'line', source: 'stretches', filter: ['!=', ['get', 's'], 0],
            layout: { 'line-cap': 'butt' },
            paint: {
              'line-color': ['match', ['get', 's'], 1, STATE_STYLE.surface_not_recorded.colour, 2, STATE_STYLE.no_footpath.colour, STATE_STYLE.not_observed.colour],
              'line-width': width([0.4, 0.7, 1.4, 2.5, 5]),
              'line-dasharray': [1, 1.5],
            } },
          { id: 'selected-halo', type: 'line', source: 'stretches', filter: ['==', ['get', 'p'], -1],
            layout: { 'line-cap': 'round' },
            paint: { 'line-color': '#ffffff', 'line-width': ['interpolate', ['linear'], ['zoom'], 12, 6, 18, 18], 'line-opacity': 0.9, 'line-blur': 1 } },
          { id: 'fabric', type: 'line', source: 'stretches', filter: ['==', ['get', 's'], 0],
            layout: { 'line-cap': 'butt', 'line-join': 'round', 'line-sort-key': sortKey },
            paint: { 'line-color': colourExpression('material', summary), 'line-width': width([0.5, 0.9, 1.8, 4, 9]) } },
          { id: 'labels', type: 'symbol', source: 'omt', 'source-layer': 'transportation_name', minzoom: 15,
            layout: { 'text-field': ['get', 'name'], 'text-font': ['Noto Sans Regular'], 'text-size': 11, 'symbol-placement': 'line' },
            paint: { 'text-color': '#8d8a99', 'text-halo-color': '#131217', 'text-halo-width': 1.5 } },
          ...(['signals', 'lifts', 'stairs'] as const).map((layer) => ({
            id: `authority-${layer}`, type: 'circle' as const, source: 'authority', filter: ['==', ['get', 'layer'], layer] as ExpressionSpecification,
            layout: { visibility: 'none' as const },
            paint: {
              'circle-color': AUTHORITY_STYLE[layer].colour,
              'circle-radius': ['interpolate', ['linear'], ['zoom'], 12, 2.5, 17, 7] as ExpressionSpecification,
              'circle-stroke-color': '#131217', 'circle-stroke-width': 1.2,
            },
          })),
        ],
      },
    });
    m.addControl(new maplibregl.NavigationControl({ visualizePitch: true }), 'bottom-right');
    m.addControl(new maplibregl.ScaleControl({ unit: 'metric' }), 'bottom-right');
    const clickable = ['fabric', 'gaps'];
    m.on('click', (e) => {
      const box: [maplibregl.PointLike, maplibregl.PointLike] = [[e.point.x - 6, e.point.y - 6], [e.point.x + 6, e.point.y + 6]];
      const hit = m.queryRenderedFeatures(box, { layers: clickable })[0];
      setSelected(hit ? (hit.properties as Props).p : null);
    });
    m.on('mousemove', (e) => {
      const box: [maplibregl.PointLike, maplibregl.PointLike] = [[e.point.x - 6, e.point.y - 6], [e.point.x + 6, e.point.y + 6]];
      m.getCanvas().style.cursor = m.queryRenderedFeatures(box, { layers: clickable }).length ? 'pointer' : '';
    });
    m.on('load', () => setReady(true));
    if (import.meta.env.DEV) (window as unknown as { __map: MLMap }).__map = m;
    map.current = m;
    return () => { m.remove(); map.current = null; };
  }, [data, summary, stats]);

  // Colour mode and focus.
  useEffect(() => {
    const m = map.current;
    if (!m || !ready || !summary) return;
    m.setPaintProperty('fabric', 'line-color', colourExpression(mode, summary));
    const focusIndex = focus === null ? -1 : summary.materials.indexOf(focus);
    m.setPaintProperty('fabric', 'line-opacity', focusIndex < 0 ? 1 : ['case', ['==', ['get', 'm'], focusIndex], 1, 0.1]);
    m.setLayoutProperty('gaps', 'visibility', showGaps ? 'visible' : 'none');
  }, [mode, focus, ready, summary, showGaps]);

  useEffect(() => {
    const m = map.current;
    if (!m || !ready) return;
    for (const layer of ['stairs', 'lifts', 'signals'] as const) m.setLayoutProperty(`authority-${layer}`, 'visibility', overlays[layer] ? 'visible' : 'none');
    for (const layer of ['building', 'labels', 'water', 'park']) m.setLayoutProperty(layer, 'visibility', reference ? 'visible' : 'none');
  }, [overlays, reference, ready]);

  // Selection: halo and detail.
  useEffect(() => {
    const m = map.current;
    if (m && ready) m.setFilter('selected-halo', ['==', ['get', 'p'], selected ?? -1]);
    setDetail(null);
    if (selected === null || !summary) return;
    let cancelled = false;
    // Detail files hold shard_size photos each, keyed by photo index.
    fetch(`/data/photos/${Math.floor(selected / summary.shard_size)}.json`)
      .then((r) => r.json())
      .then((shard: Record<string, PhotoDetail>) => { if (!cancelled) setDetail(shard[String(selected)] ?? null); })
      .catch(() => undefined);
    return () => { cancelled = true; };
  }, [selected, ready, summary]);

  const focusMaterial = (name: string) => { setMode('material'); setFocus((f) => (f === name ? null : name)); };

  if (error) return <main className="error">{error}</main>;

  return (
    <div className="app">
      <div ref={container} className="map" role="application" aria-label="Map of footpath materials in the City of Sydney" />
      <section className="panel" aria-label="Map key and controls">
        <header>
          <h1>Sydney's footpaths, by what they're made of</h1>
          {stats && summary && (
            <p className="lede">
              {km(stats.total)} of footpath sides across the City of Sydney, in {summary.stretches.toLocaleString('en-AU')} stretches.
              Each stretch takes its material from the survey photo nearest to it.
            </p>
          )}
        </header>

        <div className="modes" role="radiogroup" aria-label="Colour by">
          {MODES.map((m) => (
            <button key={m.id} role="radio" aria-checked={mode === m.id} title={m.hint} className={mode === m.id ? 'on' : ''}
              onClick={() => { setMode(m.id); if (m.id !== 'material') setFocus(null); }}>{m.label}</button>
          ))}
        </div>

        {stats && summary && <Legend mode={mode} stats={stats} summary={summary} focus={focus} onFocus={focusMaterial} />}

        <fieldset className="toggles">
          <legend>Layers</legend>
          <label><input type="checkbox" checked={showGaps} onChange={(e) => setShowGaps(e.target.checked)} /> Gaps in the survey (dashed)</label>
          <label><input type="checkbox" checked={reference} onChange={(e) => setReference(e.target.checked)} /> Water, parks, buildings, street names</label>
          {(['stairs', 'lifts', 'signals'] as const).map((layer) => (
            <label key={layer}>
              <input type="checkbox" checked={overlays[layer]} onChange={(e) => setOverlays((o) => ({ ...o, [layer]: e.target.checked }))} />
              <span className="dot" style={{ background: AUTHORITY_STYLE[layer].colour }} /> {AUTHORITY_STYLE[layer].label}
            </label>
          ))}
        </fieldset>

        <div className="actions">
          <button onClick={() => setTable(true)}>Street table</button>
        </div>

        <details className="about">
          <summary>About this data</summary>
          <p>Materials come from Street View photos taken from the roadway, labelled by a vision model. Almost none were checked by a person.
            Model confidence barely varies, so it is not shown.</p>
          <p>About 29% of photos have no imagery date, and most dated photos are from 2021 or earlier. Switch to <em>Imagery year</em> to see how old each stretch is.</p>
          <p>"No footpath recorded" is often the far side of a divided road. It does not mean a barrier.</p>
          {summary && <p>Snapshot generated {new Date(summary.snapshot_generated_at).toLocaleDateString('en-AU', { dateStyle: 'long' })}.</p>}
        </details>
      </section>

      {selected !== null && <Detail detail={detail} onClose={() => setSelected(null)} />}
      {table && summary && <StreetTable summary={summary} onClose={() => setTable(false)} />}
    </div>
  );
}

function Legend({ mode, stats, summary, focus, onFocus }: { mode: Mode; stats: Stats; summary: Summary; focus: string | null; onFocus: (m: string) => void }) {
  const total = stats.total;
  const bar = (v: number, colour: string) => (
    <span className="bar" aria-hidden="true"><span style={{ width: `${Math.max(0.6, (v / total) * 100 * 1.4)}%`, background: colour }} /></span>
  );
  if (mode === 'material') {
    return (
      <div className="legend">
        {FAMILIES.map((family) => {
          const rows = family.materials.filter((m) => stats.material[summary.materials.indexOf(m)] > 0);
          if (!rows.length) return null;
          return (
            <div key={family.name} className="family">
              <h2>{family.name}</h2>
              {rows.map((m) => {
                const v = stats.material[summary.materials.indexOf(m)];
                return (
                  <button key={m} className={`row ${focus === m ? 'on' : ''} ${focus && focus !== m ? 'dim' : ''}`} aria-pressed={focus === m}
                    onClick={() => onFocus(m)} title={focus === m ? 'Show all materials' : `Show only ${pretty(m).toLowerCase()}`}>
                    <span className="swatch" style={{ background: MATERIAL_COLOURS[m] }} />
                    <span className="name">{pretty(m)}</span>
                    {bar(v, MATERIAL_COLOURS[m])}
                    <span className="value">{km(v)}</span>
                  </button>
                );
              })}
            </div>
          );
        })}
        <Gaps stats={stats} summary={summary} />
      </div>
    );
  }
  if (mode === 'year') {
    const years = [...stats.year.entries()].sort((a, b) => a[0] - b[0]);
    const colourFor = (y: number) => YEAR_STOPS.reduce((c, [stop, col]) => (y >= stop ? col : c), YEAR_STOPS[0][1]);
    const max = Math.max(...years.map(([, v]) => v));
    return (
      <div className="legend">
        <h2>Footpath length by imagery year</h2>
        <div className="years" role="list">
          {years.map(([y, v]) => (
            <div key={y} className="year" role="listitem" title={`${y < 0 ? 'Undated' : y}: ${km(v)}`}>
              <span className="col" style={{ height: `${(v / max) * 100}%`, background: y < 0 ? '#34333a' : colourFor(y) }} />
              <span className="lab">{y < 0 ? '?' : `'${String(y).slice(2)}`}</span>
            </div>
          ))}
        </div>
        <p className="note">"?" is undated imagery: {km(stats.year.get(-1) ?? 0)}.</p>
      </div>
    );
  }
  const names = mode === 'texture' ? summary.textures : summary.finishes;
  const colours = mode === 'texture' ? TEXTURE_COLOURS : FINISH_COLOURS;
  const values = mode === 'texture' ? stats.texture : stats.finish;
  const recorded = values.reduce((a, b) => a + b, 0);
  return (
    <div className="legend">
      {names.map((n, i) => (colours[n] ? (
        <div key={n} className="row static">
          <span className="swatch" style={{ background: colours[n] }} />
          <span className="name">{pretty(n)}</span>
          {bar(values[i], colours[n])}
          <span className="value">{km(values[i])}</span>
        </div>
      ) : null))}
      <p className="note">Recorded on {km(recorded)} of {km(stats.material.reduce((a, b) => a + b, 0))} with a known material. Dark grey means not recorded.</p>
    </div>
  );
}

function Gaps({ stats, summary }: { stats: Stats; summary: Summary }) {
  return (
    <div className="family gaps">
      <h2>Gaps</h2>
      {(['surface_not_recorded', 'no_footpath', 'not_observed'] as const).map((s) => (
        <div key={s} className="row static">
          <span className="swatch dashed" style={{ color: STATE_STYLE[s].colour }} />
          <span className="name">{STATE_STYLE[s].label}</span>
          <span className="value">{km(stats.state[summary.states.indexOf(s)])}</span>
        </div>
      ))}
    </div>
  );
}
