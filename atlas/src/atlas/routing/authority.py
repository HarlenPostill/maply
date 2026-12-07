"""Government asset registers, as `authoritative` evidence for crossings, stairs and lifts.

`python -m atlas sources` fetches them once for the survey area (plus a margin) and writes
`var/authority_sources.json`. The routing service only ever reads that file.

- **Transport for NSW traffic signals** (CC BY): every TfNSW-managed signal site. A `pedestrian`
  site is a signalised pedestrian crossing; a `vehicle` site is a signalised intersection, which
  usually, but not on every arm, has pedestrian signals.
- **City of Sydney stairs and lifts** (City of Sydney Open Data Hub): public stairs with step
  counts, handrails and the closest alternative route, and public lifts and escalators.

Precedence: Maply survey observations come first and are never overridden. These registers
only fill facts the survey does not hold. A TfNSW pedestrian signal on a crossing's arm sets that
crossing's `signals` fact, and the existing crossing cost rules then apply (a signalised crossing
is cheaper only where kerbs are also mapped lowered or flush). A vehicle signal site is reported,
not costed, because it does not say which arms have pedestrian signals. Stairs and lifts never
exclude or cost anything: their points are approximate, so they only warn on nearby route legs.
Nothing here is observed or verified by Maply.
"""
from __future__ import annotations

import hashlib
import json
import logging
import re
import urllib.parse
import urllib.request
import zipfile
from dataclasses import dataclass
from datetime import datetime, timezone
from io import BytesIO
from pathlib import Path
from xml.etree import ElementTree

from atlas.routing.geo import SegmentGrid, dist, locate

FORMAT = 'maply-authority-sources/1'
log = logging.getLogger('atlas.authority')

TFNSW_PACKAGE = 'https://opendata.transport.nsw.gov.au/data/api/3/action/package_show?id=traffic-lights-location'
COS_SERVICE = 'https://services1.arcgis.com/cNVyNtjGVZybOQWZ/arcgis/rest/services/{}/FeatureServer/0/query'
SOURCES = {
    'tfnsw_traffic_signals': {
        'publisher': 'Transport for NSW', 'dataset': 'Traffic Lights Location',
        'page': 'https://opendata.transport.nsw.gov.au/dataset/traffic-lights-location',
        'licence': 'CC BY 4.0', 'attribution': '© Transport for NSW. Licensed under CC BY 4.0.'},
    'cos_stairs': {
        'publisher': 'City of Sydney', 'dataset': 'Stairs',
        'page': 'https://data.cityofsydney.nsw.gov.au/', 'licence': 'CC BY 4.0 (City of Sydney Open Data Hub terms)',
        'attribution': '© City of Sydney. Licensed under CC BY 4.0.'},
    'cos_lifts': {
        'publisher': 'City of Sydney', 'dataset': 'Lifts',
        'page': 'https://data.cityofsydney.nsw.gov.au/', 'licence': 'CC BY 4.0 (City of Sydney Open Data Hub terms)',
        'attribution': '© City of Sydney. Licensed under CC BY 4.0.'},
}
USER_AGENT = 'maply-atlas/0.1 (route preview data build)'


# ------------------------------------------------------------------------------------- fetch

def _get(url: str, timeout: float = 120) -> bytes:
    from atlas.routing.osm import tls_context
    req = urllib.request.Request(url, headers={'User-Agent': USER_AGENT})
    with urllib.request.urlopen(req, timeout=timeout, context=tls_context()) as r:
        return r.read()


def xlsx_rows(data: bytes) -> list[dict]:
    """The first sheet as dicts keyed by the header row (stdlib only; cells are placed by reference)."""
    m = '{http://schemas.openxmlformats.org/spreadsheetml/2006/main}'
    z = zipfile.ZipFile(BytesIO(data))
    shared = []
    if 'xl/sharedStrings.xml' in z.namelist():
        shared = [''.join(t.text or '' for t in si.iter(m + 't'))
                  for si in ElementTree.fromstring(z.read('xl/sharedStrings.xml')).findall(m + 'si')]
    rows = []
    for row in ElementTree.fromstring(z.read('xl/worksheets/sheet1.xml')).iter(m + 'row'):
        cells = {}
        for c in row.findall(m + 'c'):
            v = c.find(m + 'v')
            if v is None:
                t = c.find(f'.//{m}t')
                value = t.text if t is not None else None
            else:
                value = shared[int(v.text)] if c.get('t') == 's' else v.text
            cells[re.match(r'[A-Z]+', c.get('r')).group()] = value
        rows.append(cells)
    if not rows:
        return []
    header = rows[0]
    return [{header[k].strip(): (v.strip() if isinstance(v, str) else v) for k, v in r.items() if header.get(k)}
            for r in rows[1:]]


def signals_from_rows(rows: list[dict], bbox) -> list[dict]:
    s, w, n, e = bbox
    out = []
    for r in rows:
        try:
            lat, lng = float(r['Latitude']), float(r['Longitude'])
        except (KeyError, TypeError, ValueError):
            continue
        if not (s <= lat <= n and w <= lng <= e):
            continue
        kind = (r.get('Asset_Type') or '').strip().lower()
        if kind not in ('pedestrian', 'vehicle'):
            continue
        streets = [r[k].strip().title() for k in ('Street 1', 'Street 2', 'Street 3') if r.get(k)]
        out.append({'id': str(r.get('Equipment_ID')), 'kind': kind, 'streets': streets,
                    'lng': round(lng, 7), 'lat': round(lat, 7)})
    out.sort(key=lambda x: (x['kind'], x['id']))
    return out


def _features(layer: str, bbox) -> list[dict]:
    s, w, n, e = bbox
    q = urllib.parse.urlencode({'where': '1=1', 'outFields': '*', 'f': 'geojson', 'outSR': 4326,
                                'geometry': f'{w},{s},{e},{n}', 'geometryType': 'esriGeometryEnvelope',
                                'inSR': 4326, 'spatialRel': 'esriSpatialRelIntersects', 'resultRecordCount': 2000})
    doc = json.loads(_get(COS_SERVICE.format(layer) + '?' + q))
    if doc.get('properties', {}).get('exceededTransferLimit'):
        raise SystemExit(f'City of Sydney {layer}: more than 2000 features; page the query.')
    return [f for f in doc.get('features', []) if f.get('geometry', {}).get('type') == 'Point']


def stairs_from_features(features: list[dict]) -> list[dict]:
    out = []
    for f in features:
        p, (lng, lat) = f['properties'], f['geometry']['coordinates'][:2]
        steps = p.get('No_Steps')
        out.append({'id': str(p.get('ID') or p.get('OBJECTID')).strip(), 'name': (p.get('Name') or '').strip() or None,
                    'steps': int(steps) if isinstance(steps, (int, float)) and steps > 0 else None,
                    'handrails': _yes_no(p.get('HandRails')), 'tactile': _yes_no(p.get('TGSI')),
                    'alternative': (p.get('ClosestAlternateRoutes') or '').strip() or None,
                    'lng': round(lng, 7), 'lat': round(lat, 7)})
    return sorted(out, key=lambda x: x['id'])


def lifts_from_features(features: list[dict]) -> list[dict]:
    out = []
    for f in features:
        p, (lng, lat) = f['properties'], f['geometry']['coordinates'][:2]
        ident = str(p.get('ID') or p.get('OBJECTID')).strip()
        name = (p.get('Name') or '').strip() or None
        kind = 'escalator' if ident.upper().startswith('ES') or 'escalator' in (name or '').lower() else 'lift'
        width = p.get('DoorWidth')
        out.append({'id': ident, 'name': name, 'kind': kind,
                    'door_width_m': _width_m(width), 'continuous_path': _yes_no(p.get('ContinuousPath')),
                    'lng': round(lng, 7), 'lat': round(lat, 7)})
    return sorted(out, key=lambda x: x['id'])


def _yes_no(v):
    v = (v or '').strip().lower() if isinstance(v, str) else v
    return True if v == 'yes' else False if v == 'no' else None


def _width_m(v) -> float | None:
    """Door widths are recorded inconsistently (mm, cm or m); keep only plausible values, in metres."""
    try:
        x = float(re.sub(r'[^0-9.]', '', str(v))) if v not in (None, '') else None
    except ValueError:
        return None
    if x is None or x <= 0:
        return None
    for scale in (1, 0.01, 0.001):
        if 0.6 <= x * scale <= 3.0:
            return round(x * scale, 2)
    return None


def build(coverage_file: Path, output: Path) -> dict:
    from atlas.routing.osm import bbox_of
    bbox = bbox_of(coverage_file)
    package = json.loads(_get(TFNSW_PACKAGE))['result']
    xlsx = [r for r in package['resources'] if r['url'].lower().endswith('.xlsx')]
    if not xlsx:
        raise SystemExit('TfNSW traffic lights: no spreadsheet resource in the dataset.')
    resource = max(xlsx, key=lambda r: r.get('last_modified') or '')
    signals = signals_from_rows(xlsx_rows(_get(resource['url'])), bbox)
    stairs = stairs_from_features(_features('Stairs', bbox))
    lifts = lifts_from_features(_features('Lifts', bbox))
    now = datetime.now(timezone.utc).isoformat(timespec='seconds')
    sources = {k: {**v, 'retrieved_at': now} for k, v in SOURCES.items()}
    sources['tfnsw_traffic_signals']['file'] = resource['url'].rsplit('/', 1)[-1]
    sources['tfnsw_traffic_signals']['file_modified'] = resource.get('last_modified')
    doc = {'format': FORMAT, 'generated_at': now, 'bbox': [round(v, 6) for v in bbox], 'sources': sources,
           'signals': signals, 'stairs': stairs, 'lifts': lifts}
    output.parent.mkdir(parents=True, exist_ok=True)
    tmp = output.with_suffix('.tmp')
    tmp.write_text(json.dumps(doc, separators=(',', ':')))
    tmp.replace(output)
    return {'output': str(output), 'signals': {k: sum(s['kind'] == k for s in signals) for k in ('pedestrian', 'vehicle')},
            'stairs': len(stairs), 'lifts': sum(x['kind'] == 'lift' for x in lifts),
            'escalators': sum(x['kind'] == 'escalator' for x in lifts)}


def load(path: Path | None) -> dict | None:
    if not path or not path.is_file():
        return None
    doc = json.loads(path.read_text())
    if doc.get('format') != FORMAT:
        raise ValueError(f'{path} is not a {FORMAT} file')
    return doc


def content_digest(doc: dict | None) -> str:
    if doc is None:
        return 'none'
    payload = json.dumps([doc.get('signals', []), doc.get('stairs', []), doc.get('lifts', [])],
                         sort_keys=True, separators=(',', ':'))
    return hashlib.sha256(payload.encode()).hexdigest()


# ------------------------------------------------------------------------------------- apply

SIGNAL_ARM_M = 15.0          # a pedestrian signal this close to a junction arm's centreline ...
SIGNAL_REACH_M = 30.0        # ... and this close to the junction signals that arm's crossing
MIDBLOCK_SIGNAL_M = 20.0     # a pedestrian signal this close to a mapped mid-block crossing signals it
VEHICLE_SITE_M = 30.0        # a vehicle signal site this close to a junction marks it signalised
STAIRS_NEAR_M = 12.0
STAIRS_ON_PATH_M = 5.0
LIFT_NEAR_M = 15.0


def apply(g, doc: dict) -> None:
    """Upgrade crossing facts from TfNSW signals and note council stairs and lifts on nearby elements."""
    proj, stats = g.proj, {}
    signals = doc.get('signals', [])
    ped = [(proj.xy(s['lng'], s['lat']), s) for s in signals if s['kind'] == 'pedestrian']
    veh = [(proj.xy(s['lng'], s['lat']), s) for s in signals if s['kind'] == 'vehicle']
    junctions = [el for el in g.elements if el.kind == 'crossing' and el.edge is not None]
    by_node: dict[int, list] = {}
    for el in junctions:
        by_node.setdefault(el.node_id, []).append(el)
    node_grid = SegmentGrid(cell=50.0)
    for node in by_node:
        q = g.node_xy[node]
        node_grid.add_line([q, q], node)

    # Vehicle signal sites: the junction is signalised (arms unknown). Reported, never costed.
    marked_nodes = set()
    for p, s in veh:
        near = [(dist(a, p), node) for a, _, node in node_grid.near(p, VEHICLE_SITE_M) if dist(a, p) <= VEHICLE_SITE_M]
        if near:
            node = min(near)[1]
            marked_nodes.add(node)
            for el in by_node[node]:
                facts = dict(el.mapped or {'source': None, 'osm_node_id': None, 'crossing': None, 'kerb': None,
                                           'tactile_paving': None, 'signals': None})
                facts['intersection_signals'] = {'source': 'transport_for_nsw', 'equipment_id': s['id']}
                el.mapped = facts
    stats['vehicle_signal_sites_matched'] = len(marked_nodes)

    # Pedestrian signals: the nearest junction arm, else the nearest mapped mid-block crossing.
    midblock = SegmentGrid(cell=50.0)
    for el in g.elements:
        if el.kind == 'mapped_path':
            for cut in el.path_crossings:
                midblock.add_line([cut[2], cut[2]], cut)
    ped_arms = ped_mid = 0
    for p, s in ped:
        best = None
        for a, _, node in node_grid.near(p, SIGNAL_REACH_M):
            if dist(a, p) > SIGNAL_REACH_M:
                continue
            for el in by_node[node]:
                piece = g.pieces[el.edge.id]
                loc = locate(piece['line'], piece['cum'], p)
                from_end = loc.along if el.arm_at_start else piece['cum'][-1] - loc.along
                if loc.distance <= SIGNAL_ARM_M and from_end <= SIGNAL_REACH_M:
                    score = loc.distance + 0.25 * from_end
                    if best is None or score < best[0]:
                        best = (score, el)
        if best is not None:
            el = best[1]
            el.mapped = _signalised(el.mapped, s, proj.lnglat(*p))
            el.cost_flat = _crossing_cost(g.policy, el.mapped)
            ped_arms += 1
            continue
        near = [(dist(a, p), cut) for a, _, cut in midblock.near(p, MIDBLOCK_SIGNAL_M) if dist(a, p) <= MIDBLOCK_SIGNAL_M]
        if near:
            cut = min(near, key=lambda x: x[0])[1]
            cut[3].update(_signalised(cut[3], s, cut[3].get('at')))   # costed per traversal from these facts
            ped_mid += 1
    stats['pedestrian_signals'] = len(ped)
    stats['pedestrian_signals_on_junction_arms'] = ped_arms
    stats['pedestrian_signals_on_midblock_crossings'] = ped_mid

    # Stairs and lifts: notes on nearby footpath sides and mapped paths. Never an exclusion.
    grid = SegmentGrid(cell=50.0)
    for el in g.elements:
        if el.kind in ('footpath_side', 'mapped_path') and not el.join and el.line:
            grid.add_line(el.line, el.index)
    stats['stairs'], stats['stairs_near_route_elements'] = len(doc.get('stairs', [])), 0
    for s in doc.get('stairs', []):
        p = proj.xy(s['lng'], s['lat'])
        hits = _near_elements(g, grid, p, STAIRS_NEAR_M)
        stats['stairs_near_route_elements'] += bool(hits)
        for el, along, gap in hits:
            # Prominent only where a mapped path runs right by the stairs and may be them.
            severity = 'prominent' if el.kind == 'mapped_path' and gap <= STAIRS_ON_PATH_M else 'info'
            _note(el, Note('council_stairs_nearby', severity, along, STAIRS_NEAR_M, s['id'], proj.lnglat(*p), _stairs_text(s)))
    stats['lifts'], stats['lifts_near_route_elements'] = len(doc.get('lifts', [])), 0
    for s in doc.get('lifts', []):
        p = proj.xy(s['lng'], s['lat'])
        hits = [(el, along) for el, along, _ in _near_elements(g, grid, p, LIFT_NEAR_M) if el.kind == 'mapped_path']
        stats['lifts_near_route_elements'] += bool(hits)
        for el, along in hits:
            _note(el, Note('council_lift_nearby', 'info', along, LIFT_NEAR_M, s['id'], proj.lnglat(*p), _lift_text(s)))
    g.authority_stats = stats


def _signalised(facts: dict | None, s: dict, at) -> dict:
    out = dict(facts or {'source': None, 'osm_node_id': None, 'crossing': None, 'kerb': None, 'tactile_paving': None})
    out['signals'] = True
    out['signals_source'] = 'transport_for_nsw'
    out['tfnsw_equipment_id'] = s['id']
    if out.get('at') is None:
        out['at'] = at
    return out


def _crossing_cost(policy, facts) -> float:
    from atlas.routing.graph import crossing_penalty
    return crossing_penalty(policy, facts)


def _near_elements(g, grid, p, reach) -> list[tuple]:
    """(element, metres along it, distance) for each footpath side or mapped path within reach of p."""
    out, seen = [], set()
    for _, _, idx in grid.near(p, reach):
        if idx in seen:
            continue
        seen.add(idx)
        el = g.elements[idx]
        loc = locate(el.line, el.cum, p)
        if loc.distance <= reach:
            out.append((el, loc.along * el.scale, loc.distance))
    return out


@dataclass(frozen=True, slots=True)
class Note:
    """A warning tied to a place on an element: reported when a route passes within `reach` of `along`."""
    code: str
    severity: str
    along: float
    reach: float
    ref: str
    at: list
    message: str


def _note(el, note):
    if not el.notes:
        el.notes = []
    el.notes.append(note)


def _stairs_text(s: dict) -> str:
    what = f'{s["steps"]} steps' if s.get('steps') else 'stairs'
    rails = {True: ', with handrails', False: ', without handrails'}.get(s.get('handrails'), '')
    alt = f' The council lists {s["alternative"]} as the closest alternative.' if s.get('alternative') else ''
    name = f' ({s["name"]})' if s.get('name') else ''
    return (f'The City of Sydney records public stairs near here{name}: {what}{rails}. Maply has not checked whether '
            f'this route uses them.{alt}')


def _lift_text(s: dict) -> str:
    kind = 'an escalator' if s['kind'] == 'escalator' else 'a public lift'
    name = f' ({s["name"]})' if s.get('name') else ''
    width = f', door width {s["door_width_m"]:.2f} m' if s.get('door_width_m') else ''
    return (f'The City of Sydney records {kind} near here{name}{width}. Lifts can be out of service; '
            'this is not checked by Maply.')
