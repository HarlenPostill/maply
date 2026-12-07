"""Longitudinal grades from the NSW 5 m elevation model (approximate).

`python -m atlas elevation` samples NSW Spatial Services' public `NSW_5M_Elevation`
ImageServer every few metres along every street piece and mapped path in the graph, and
writes `var/elevation_samples.json`. Lines are keyed by a digest of their geometry, so the
file survives routing-graph id changes and a changed line is simply re-sampled.

The routing service only reads the file. A grade is the height change over a window of
about 30 m, so short ramps, kerbs and cross slopes are invisible to it, and a stretch the
model gets badly wrong (bridges, cuttings) is reported as no data rather than as steep.
"""
from __future__ import annotations

import hashlib
import json
import logging
import time
import urllib.error
import urllib.parse
import urllib.request
from bisect import bisect_left
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path

from atlas.routing.geo import point_at

FORMAT = 'maply-elevation-samples/1'
SOURCE = 'NSW 5 m elevation (NSW Spatial Services, NSW_5M_Elevation)'
ATTRIBUTION = '© State of New South Wales (Spatial Services, Department of Customer Service)'
SERVICE = 'https://maps.six.nsw.gov.au/arcgis/rest/services/public/NSW_5M_Elevation/ImageServer/getSamples'
SPACING_M = 10.0
BATCH = 250   # nearest-cell samples; the service fails on bilinear interpolation and large batches

log = logging.getLogger('atlas.grade')


@dataclass(slots=True)
class GradeInterval:
    a: float
    b: float
    category: str        # gentle, moderate, steep, no_data
    pct: float | None


def line_key(coords) -> str:
    """Digest of a line's lng/lat coordinates, rounded to about 1 cm."""
    rounded = [[round(c[0], 7), round(c[1], 7)] for c in coords]
    return hashlib.sha1(json.dumps(rounded, separators=(',', ':')).encode()).hexdigest()[:20]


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
    return hashlib.sha256(json.dumps(doc.get('lines', {}), sort_keys=True, separators=(',', ':')).encode()).hexdigest()


def category(pct: float | None, policy) -> str:
    if pct is None:
        return 'no_data'
    if pct > policy.steep_grade_pct:
        return 'steep'
    if pct >= policy.moderate_grade_pct:
        return 'moderate'
    return 'gentle'


def intervals(samples: list[list[float]] | None, length: float, scale: float, policy) -> list[GradeInterval]:
    """Partition [0, length] (metres) into grade stretches from (along_projected, height) samples."""
    if not samples or len(samples) < 2 or length <= 0:
        return ()                     # uncovered length counts as no data
    xs = [s[0] * scale for s in samples]
    hs = [s[1] for s in samples]
    half = policy.grade_window_m / 2
    if xs[-1] - xs[0] < policy.grade_window_m / 2:
        return ()

    def height(x):
        i = min(max(bisect_left(xs, x), 1), len(xs) - 1)
        x0, x1 = xs[i - 1], xs[i]
        t = 0.0 if x1 == x0 else (x - x0) / (x1 - x0)
        return hs[i - 1] + t * (hs[i] - hs[i - 1])

    out: list[GradeInterval] = []
    for i, x in enumerate(xs):
        lo_x = max(xs[0], x - half)
        hi_x = min(xs[-1], x + half)
        if hi_x - lo_x < half:        # too little line around this sample
            pct = None
        else:
            pct = abs(height(hi_x) - height(lo_x)) / (hi_x - lo_x) * 100
            if pct > policy.max_plausible_grade_pct:
                pct = None
        a = 0.0 if i == 0 else (xs[i - 1] + x) / 2
        b = length if i == len(xs) - 1 else (x + xs[i + 1]) / 2
        a, b = min(max(a, 0.0), length), min(max(b, 0.0), length)
        if b <= a:
            continue
        pct = None if pct is None else round(pct, 1)
        cat = category(pct, policy)
        if out and out[-1].category == cat and out[-1].pct == pct:
            out[-1].b = b
        else:
            out.append(GradeInterval(a, b, cat, pct))
    if out:
        out[0].a, out[-1].b = 0.0, length
    return out


def sample_positions(line, cum, spacing=SPACING_M) -> list[float]:
    total = cum[-1]
    if total <= 0:
        return [0.0]
    n = max(1, round(total / spacing))
    return [total * i / n for i in range(n + 1)]


def _query(points: list[tuple[float, float]], attempts: int = 6) -> list[float | None]:
    from atlas.routing.osm import tls_context
    geometry = json.dumps({'points': [[round(x, 7), round(y, 7)] for x, y in points], 'spatialReference': {'wkid': 4326}})
    data = urllib.parse.urlencode({'geometry': geometry, 'geometryType': 'esriGeometryMultipoint',
                                   'returnFirstValueOnly': 'true',
                                   'f': 'json'}).encode()
    delay = 5.0
    for attempt in range(attempts):
        try:
            req = urllib.request.Request(SERVICE, data=data, headers={'User-Agent': 'maply-atlas/0.1 (route grades)'})
            with urllib.request.urlopen(req, timeout=120, context=tls_context()) as r:
                doc = json.loads(r.read())
            if 'samples' not in doc:
                raise ValueError(str(doc.get('error', doc))[:200])
            values: list[float | None] = [None] * len(points)
            for s in doc['samples']:
                try:
                    v = float(s['value'])
                    values[s['locationId']] = v if -100 < v < 3000 else None
                except (TypeError, ValueError, KeyError):
                    pass
            return values
        except (OSError, ValueError) as exc:   # URLError, timeouts and resets are OSErrors
            log.warning('elevation request %d/%d failed: %s', attempt + 1, attempts, str(exc)[:120])
            time.sleep(delay)
            delay *= 2
    raise SystemExit('The elevation service did not answer.')


class LocalDem:
    """Heights from downloaded DEM tiles (GeoTIFF or ESRI ASCII grid), e.g. NSW 1 m LiDAR tiles ordered from ELVIS.

    Needs the optional `dem` extra (rasterio): `uv sync --extra dem`. Points are transformed into each tile's own
    CRS; where tiles overlap the finest one wins. A point on no tile, or on a nodata cell, has no height.
    """

    def __init__(self, paths: list[Path], attribution: str):
        try:
            import rasterio
        except ImportError:
            raise SystemExit('Sampling local DEM tiles needs rasterio: run `uv sync --extra dem`.') from None
        self.datasets = sorted((rasterio.open(p) for p in paths), key=lambda d: abs(d.res[0] * d.res[1]))
        if not self.datasets:
            raise SystemExit('No DEM tiles given.')
        res = min(abs(d.res[0]) for d in self.datasets)
        names = sorted({Path(d.name).name for d in self.datasets})
        self.source = (f'Local DEM, {res:g} m ({len(names)} tile{"s" if len(names) != 1 else ""}: '
                       f'{", ".join(names[:3])}{" …" if len(names) > 3 else ""})')
        self.attribution = attribution
        self.service = 'local files'

    def __call__(self, points: list[tuple[float, float]]) -> list[float | None]:
        from rasterio.warp import transform
        out: list[float | None] = [None] * len(points)
        lngs, lats = [p[0] for p in points], [p[1] for p in points]
        for ds in self.datasets:
            todo = [i for i, v in enumerate(out) if v is None]
            if not todo:
                break
            xs, ys = transform('EPSG:4326', ds.crs, [lngs[i] for i in todo], [lats[i] for i in todo])
            b = ds.bounds
            inside = [(i, x, y) for i, x, y in zip(todo, xs, ys) if b.left <= x < b.right and b.bottom < y <= b.top]
            if not inside:
                continue
            nodata = ds.nodata
            for (i, _, _), value in zip(inside, ds.sample([(x, y) for _, x, y in inside], indexes=1)):
                v = float(value[0])
                if (nodata is None or v != nodata) and -100 < v < 3000:
                    out[i] = v
        return out

    def close(self):
        for ds in self.datasets:
            ds.close()


def build(graph, output: Path, previous: dict | None = None, sampler: LocalDem | None = None,
          spacing: float = SPACING_M) -> dict:
    """Sample every street piece and mapped path in `graph`. Reuses unchanged lines from `previous` when it
    came from the same source at the same spacing. `sampler` replaces the NSW 5 m service with local tiles."""
    source = sampler.source if sampler else SOURCE
    query = sampler if sampler else _query
    batch = 5000 if sampler else BATCH
    lines: dict[str, tuple] = {}
    for piece in graph.pieces.values():
        lines[line_key(piece['edge'].coords)] = (piece['line'], piece['cum'])
    for el in graph.elements:
        if el.kind == 'mapped_path' and not el.join:
            lines[line_key(el.coords)] = (el.line, el.cum)
    same = (previous or {}).get('source') == source and (previous or {}).get('spacing_m') == spacing
    old = (previous or {}).get('lines', {}) if same else {}
    out = {k: v for k, v in old.items() if k in lines}
    todo = []
    for key, (line, cum) in lines.items():
        if key in out:
            continue
        for along in sample_positions(line, cum, spacing):
            todo.append((key, along, graph.proj.lnglat(*point_at(line, cum, along))))
    log.info('%d lines, %d reused, %d points to sample', len(lines), len(out), len(todo))
    expected: dict[str, int] = {}
    for key, _, _ in todo:
        expected[key] = expected.get(key, 0) + 1
    got: dict[str, list] = {}
    done: dict[str, int] = {}

    def save():
        # Only lines whose every point was asked for are kept, so a resumed run re-samples partial ones.
        for key, samples in got.items():
            if done.get(key) == expected[key]:
                out[key] = sorted(samples)
        doc = {'format': FORMAT, 'source': source, 'attribution': sampler.attribution if sampler else ATTRIBUTION,
               'service': sampler.service if sampler else SERVICE,
               'spacing_m': spacing, 'generated_at': datetime.now(timezone.utc).isoformat(), 'lines': out}
        output.parent.mkdir(parents=True, exist_ok=True)
        tmp = output.with_suffix('.tmp')
        tmp.write_text(json.dumps(doc, separators=(',', ':')))
        tmp.replace(output)

    for i in range(0, len(todo), batch):
        chunk = todo[i:i + batch]
        values = query([p for _, _, p in chunk])
        for (key, along, _), h in zip(chunk, values):
            done[key] = done.get(key, 0) + 1
            if h is not None:
                got.setdefault(key, []).append([round(along, 2), round(h, 2)])
        n = i // batch + 1
        if n % 40 == 0:
            save()
            log.info('sampled %d / %d points (checkpoint written)', min(i + batch, len(todo)), len(todo))
    save()
    return {'lines': len(out), 'sampled_points': len(todo), 'missing_lines': len(lines) - len(out), 'output': str(output)}
