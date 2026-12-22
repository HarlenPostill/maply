"""OpenStreetMap pedestrian ways (including indoor corridors), crossings, kerbs and lifts, as `mapped` evidence.

`python -m atlas osm` fetches them once from the public Overpass API for the survey
area (plus a margin) and writes `var/osm_pedestrian.json` (ODbL, attribution kept).
The routing service only ever reads that file. Nothing from OSM is ever called
observed or verified: it is what OpenStreetMap contributors mapped.
"""
from __future__ import annotations

import hashlib
import json
import logging
import os
import ssl
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

FORMAT = 'maply-osm-pedestrian/1'
ATTRIBUTION = '© OpenStreetMap contributors. Available under the Open Database License (ODbL) 1.0.'
MIRRORS = ('https://overpass-api.de/api/interpreter',
           'https://overpass.kumi.systems/api/interpreter',
           'https://overpass.private.coffee/api/interpreter')
WAY_HIGHWAYS = ('footway', 'path', 'pedestrian', 'steps', 'cycleway', 'corridor')
WAY_TAGS = ('highway', 'footway', 'name', 'surface', 'smoothness', 'width', 'incline', 'wheelchair', 'access',
            'foot', 'area', 'bridge', 'tunnel', 'layer', 'level', 'indoor', 'crossing', 'crossing:signals',
            'kerb', 'tactile_paving', 'ramp:wheelchair', 'covered')
NODE_TAGS = ('highway', 'crossing', 'crossing:signals', 'crossing:markings', 'crossing_ref', 'kerb', 'barrier',
             'tactile_paving', 'traffic_signals:sound', 'button_operated', 'wheelchair', 'level', 'opening_hours')
MARGIN_DEG = 0.004   # about 400 m around the survey boundary

log = logging.getLogger('atlas.osm')


def bbox_of(coverage_file: Path) -> tuple[float, float, float, float]:
    data = json.loads(coverage_file.read_text())
    coords = []

    def walk(x):
        if isinstance(x, list) and x and isinstance(x[0], (int, float)):
            coords.append(x)
        elif isinstance(x, list):
            for v in x:
                walk(v)
        elif isinstance(x, dict):
            for v in x.values():
                walk(v)
    walk(data)
    lngs, lats = [c[0] for c in coords], [c[1] for c in coords]
    return (min(lats) - MARGIN_DEG, min(lngs) - MARGIN_DEG, max(lats) + MARGIN_DEG, max(lngs) + MARGIN_DEG)


def queries(bbox, tiles: int = 3) -> list[str]:
    """Small tiled queries with inline geometry: cheap for the public servers, merged by id afterwards."""
    s, w, n, e = bbox
    hw = '|'.join(WAY_HIGHWAYS)
    out = []
    for i in range(tiles):
        for j in range(tiles):
            b = ','.join(f'{v:.6f}' for v in (s + (n - s) * i / tiles, w + (e - w) * j / tiles,
                                                s + (n - s) * (i + 1) / tiles, w + (e - w) * (j + 1) / tiles))
            out.append(f'[out:json][timeout:120];way["highway"~"^({hw})$"]({b});out body geom qt;'
                       f'(node["highway"="crossing"]({b});node["barrier"="kerb"]({b});node["kerb"]({b});'
                       f'node["highway"="elevator"]({b}););out body qt;')
    return out


def tls_context() -> ssl.SSLContext:
    """certifi's bundle when installed (the data-build commands run on a workstation), else the default
    trust store, else the system bundle where a framework Python ships without one (macOS). The macOS
    system bundle lacks the DigiCert G5 root that NSW Spatial Services uses."""
    try:
        import certifi
        return ssl.create_default_context(cafile=certifi.where())
    except ImportError:
        pass
    ctx = ssl.create_default_context()
    if not ctx.get_ca_certs() and os.path.isfile('/etc/ssl/cert.pem'):
        ctx = ssl.create_default_context(cafile='/etc/ssl/cert.pem')
    return ctx


def fetch(q: str, attempts: int = 8, user_agent: str = 'maply-atlas/0.1 (route preview data build)') -> dict:
    delay = 10.0
    last = None
    for attempt in range(attempts):
        url = MIRRORS[attempt % len(MIRRORS)]
        try:
            req = urllib.request.Request(url, data=urllib.parse.urlencode({'data': q}).encode(),
                                         headers={'User-Agent': user_agent})
            with urllib.request.urlopen(req, timeout=150, context=tls_context()) as r:
                body = r.read()
            doc = json.loads(body)
            if 'elements' not in doc:
                raise ValueError('no elements in the answer')
            if doc.get('remark') and 'error' in doc['remark'].lower():
                raise ValueError(doc['remark'][:200])
            return doc
        except (OSError, ValueError) as exc:   # URLError, timeouts and resets are OSErrors
            last = exc
            log.warning('overpass attempt %d/%d failed (%s): %s', attempt + 1, attempts, url.split('/')[2], str(exc)[:120])
            time.sleep(delay)
            delay = min(delay * 1.6, 120)
    raise SystemExit(f'Overpass did not answer after {attempts} attempts: {last}')


def convert(raw: dict, bbox) -> dict:
    ways, nodes, seen_ways, seen_nodes = [], [], set(), set()
    for el in raw['elements']:
        tags = el.get('tags') or {}
        if el['type'] == 'way' and tags.get('highway') in WAY_HIGHWAYS and el['id'] not in seen_ways:
            geom = el.get('geometry') or []
            ids = el.get('nodes', [])
            if len(ids) < 2 or len(geom) != len(ids) or any(g is None for g in geom):
                continue
            seen_ways.add(el['id'])
            ways.append({'way_id': el['id'], 'tags': {k: tags[k] for k in WAY_TAGS if k in tags}, 'nodes': ids,
                         'coords': [[round(g['lon'], 7), round(g['lat'], 7)] for g in geom]})
        elif el['type'] == 'node' and el['id'] not in seen_nodes and tags and any(k in tags for k in ('highway', 'kerb', 'barrier')):
            seen_nodes.add(el['id'])
            kept = {k: tags[k] for k in NODE_TAGS if k in tags}
            if kept.get('highway') in ('crossing', 'elevator') or kept.get('barrier') == 'kerb' or 'kerb' in kept:
                nodes.append({'node_id': el['id'], 'lng': round(el['lon'], 7), 'lat': round(el['lat'], 7), 'tags': kept})
    ways.sort(key=lambda w: w['way_id'])
    nodes.sort(key=lambda n: n['node_id'])
    return {'format': FORMAT, 'attribution': ATTRIBUTION, 'source': 'Overpass API',
            'osm_base': raw.get('osm3s', {}).get('timestamp_osm_base'),
            'generated_at': datetime.now(timezone.utc).isoformat(), 'bbox': [round(v, 6) for v in bbox],
            'ways': ways, 'nodes': nodes}


def build(coverage_file: Path, output: Path) -> dict:
    bbox = bbox_of(coverage_file)
    elements, base = [], None
    qs = queries(bbox)
    for i, q in enumerate(qs, 1):
        raw = fetch(q)
        elements += raw['elements']
        base = base or raw.get('osm3s', {}).get('timestamp_osm_base')
        log.info('tile %d/%d: %d elements', i, len(qs), len(raw['elements']))
        time.sleep(3)
    doc = convert({'elements': elements, 'osm3s': {'timestamp_osm_base': base}}, bbox)
    output.parent.mkdir(parents=True, exist_ok=True)
    tmp = output.with_suffix('.tmp')
    tmp.write_text(json.dumps(doc, separators=(',', ':')))
    tmp.replace(output)
    by = {}
    for w in doc['ways']:
        key = w['tags'].get('highway') + ('/sidewalk' if w['tags'].get('footway') == 'sidewalk' else
                                           '/crossing' if w['tags'].get('footway') == 'crossing' else '')
        by[key] = by.get(key, 0) + 1
    return {'ways': len(doc['ways']), 'nodes': len(doc['nodes']), 'by_highway': dict(sorted(by.items())),
            'osm_base': doc['osm_base'], 'output': str(output)}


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
    payload = json.dumps([doc.get('ways', []), doc.get('nodes', [])], sort_keys=True, separators=(',', ':'))
    return hashlib.sha256(payload.encode()).hexdigest()
