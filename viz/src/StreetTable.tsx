import { useEffect, useMemo, useRef, useState } from 'react';
import type { Summary } from './App';
import { MATERIAL_COLOURS, STATE_STYLE, pretty } from './palette';

type SortKey = 'name' | 'total' | 'material';

/** The same data as the map, as a table a screen reader can read. */
export function StreetTable({ summary, onClose }: { summary: Summary; onClose: () => void }) {
  const dialog = useRef<HTMLDialogElement>(null);
  const [query, setQuery] = useState('');
  const [sort, setSort] = useState<SortKey>('total');
  const [material, setMaterial] = useState('concrete');

  useEffect(() => {
    // No close() in cleanup: it fires onClose, which StrictMode's double effect run would trigger.
    const d = dialog.current;
    if (d && !d.open) d.showModal();
  }, []);

  const present = useMemo(() => summary.materials.filter((m) => Object.values(summary.streets).some((s) => s[m])), [summary]);
  const rows = useMemo(() => {
    const q = query.trim().toLowerCase();
    const list = Object.entries(summary.streets)
      .filter(([name]) => !q || name.toLowerCase().includes(q))
      .map(([name, mix]) => ({ name, mix, total: Object.values(mix).reduce((a, b) => a + b, 0) }));
    const share = (r: (typeof list)[number]) => (r.mix[material] ?? 0) / (r.total || 1);
    list.sort((a, b) => (sort === 'name' ? a.name.localeCompare(b.name) : sort === 'total' ? b.total - a.total : share(b) - share(a) || b.total - a.total));
    return list;
  }, [summary, query, sort, material]);

  const label = (k: string) => (k in STATE_STYLE ? STATE_STYLE[k as keyof typeof STATE_STYLE].label : pretty(k));

  return (
    <dialog ref={dialog} className="table-dialog" onClose={onClose} aria-labelledby="street-table-title">
      <header>
        <h2 id="street-table-title">Footpath materials by street</h2>
        <button className="close" onClick={onClose} aria-label="Close">×</button>
      </header>
      <div className="table-controls">
        <label>Find a street <input type="search" value={query} onChange={(e) => setQuery(e.target.value)} /></label>
        <label>Sort by
          <select value={sort} onChange={(e) => setSort(e.target.value as SortKey)}>
            <option value="total">Footpath length</option>
            <option value="name">Street name</option>
            <option value="material">Share of a material</option>
          </select>
        </label>
        {sort === 'material' && (
          <label>Material
            <select value={material} onChange={(e) => setMaterial(e.target.value)}>
              {present.map((m) => <option key={m} value={m}>{pretty(m)}</option>)}
            </select>
          </label>
        )}
        <span className="count" aria-live="polite">{rows.length.toLocaleString('en-AU')} streets</span>
      </div>
      <div className="table-scroll">
        <table>
          <caption className="sr-only">Kilometres of footpath side by material for each street. Both sides are counted.</caption>
          <thead>
            <tr><th scope="col">Street</th><th scope="col">Footpath sides</th><th scope="col">Mix</th><th scope="col">Breakdown</th></tr>
          </thead>
          <tbody>
            {rows.slice(0, 400).map((r) => (
              <tr key={r.name}>
                <th scope="row">{r.name}</th>
                <td className="num">{r.total.toFixed(2)} km</td>
                <td>
                  <span className="mix" aria-hidden="true">
                    {Object.entries(r.mix).map(([k, v]) => (
                      <span key={k} style={{ width: `${(v / r.total) * 100}%`, background: MATERIAL_COLOURS[k] ?? (STATE_STYLE as Record<string, { colour: string }>)[k]?.colour ?? '#555' }} />
                    ))}
                  </span>
                </td>
                <td className="breakdown">{Object.entries(r.mix).map(([k, v]) => `${label(k)} ${Math.round((v / r.total) * 100) || '<1'}%`).join(', ')}</td>
              </tr>
            ))}
          </tbody>
        </table>
        {rows.length > 400 && <p className="note">Showing the first 400. Search to narrow the list.</p>}
      </div>
    </dialog>
  );
}
