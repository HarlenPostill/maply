import { MATERIAL_COLOURS, pretty } from './palette';

type Tag = { value: string; evidence?: string };
export type PhotoDetail = {
  code: string;
  street: string;
  side: string;
  facing?: string;
  heading: number;
  imagery: string | null;
  status: string;
  state: string;
  image: string | null;
  hazards: number;
  model?: string;
  footpath?: { value?: string; evidence?: string };
  features?: { kind: string; where?: string; tags: Record<string, Tag> }[];
};

const STATE_TEXT: Record<string, string> = {
  material: 'Material recorded',
  surface_not_recorded: 'Footpath seen, surface not recorded',
  no_footpath: 'No footpath recorded',
  not_observed: 'Not observed',
};

const ORDER = ['surface', 'texture', 'concrete_finish', 'path_type', 'condition', 'clear_passage', 'continuity'];

export function Detail({ detail, onClose }: { detail: PhotoDetail | null; onClose: () => void }) {
  const section = detail?.features?.find((f) => f.kind === 'footpath_section' && f.tags.surface);
  const others = detail?.features?.filter((f) => f !== section) ?? [];
  const month = detail?.imagery ? new Date(`${detail.imagery}-01T00:00:00`).toLocaleDateString('en-AU', { month: 'long', year: 'numeric' }) : 'undated';
  return (
    <aside className="detail" aria-label="Selected footpath stretch" aria-live="polite">
      <button className="close" onClick={onClose} aria-label="Close">×</button>
      {!detail ? <p className="loading">Loading…</p> : (
        <>
          {detail.image && (
            <a href={`/media/images/${detail.image}`} target="_blank" rel="noreferrer" className="photo">
              <img src={`/media/thumbs/${detail.image}`} alt={`Street View photo of the ${detail.facing ?? detail.side} footpath of ${detail.street}`} loading="lazy" />
            </a>
          )}
          <h2>{detail.street}</h2>
          <p className="meta">
            {detail.facing ? `${pretty(detail.facing)} side` : `${pretty(detail.side)} side`} · imagery {month} · {detail.code}
          </p>
          <p className="state">
            {section?.tags.surface && <span className="swatch" style={{ background: MATERIAL_COLOURS[section.tags.surface.value] ?? '#888' }} />}
            {section?.tags.surface ? pretty(section.tags.surface.value) : STATE_TEXT[detail.state]}
          </p>
          {section && (
            <dl>
              {ORDER.filter((k) => section.tags[k]).map((k) => (
                <div key={k}>
                  <dt>{pretty(k)}</dt>
                  <dd><strong>{pretty(section.tags[k].value)}</strong>{section.tags[k].evidence && <span className="evidence">“{section.tags[k].evidence}”</span>}</dd>
                </div>
              ))}
            </dl>
          )}
          {!section && detail.footpath?.evidence && <p className="evidence">“{detail.footpath.evidence}”</p>}
          {others.length > 0 && (
            <>
              <h3>Also seen</h3>
              <ul className="others">
                {others.map((f, i) => (
                  <li key={i}><strong>{pretty(f.kind)}</strong>{f.tags.type ? `: ${pretty(f.tags.type.value)}` : ''}{f.where ? ` — ${f.where}` : ''}</li>
                ))}
              </ul>
            </>
          )}
          <p className="provenance">Labelled by {detail.model ?? 'a vision model'} from a Street View photo. Not checked on site.</p>
        </>
      )}
    </aside>
  );
}
