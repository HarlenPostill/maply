"""Compare elevation-model grades with the City of Sydney's Navability routes.

    uv run python -m atlas grade-check

Council rated 483 park and foreshore paths for effort (Easy, Moderate, Steep, Difficult descent,
Strenuous) from slope, surface and cross-fall. This samples the routing graph's grade intervals
every 5 m along each rated path (nearest footpath side or mapped path within 12 m) and prints how
the two agree. It is a benchmark for a new elevation source, not ground truth: the council's
rating also reflects surface and cross-fall, which the elevation model cannot see.
Data: City of Sydney, Navability routes, CC BY 4.0.
"""
from __future__ import annotations

import json
import urllib.parse
from collections import Counter, defaultdict

from atlas.routing.geo import SegmentGrid, cumulative, locate, point_at

SERVICE = 'https://services1.arcgis.com/cNVyNtjGVZybOQWZ/arcgis/rest/services/Navability_routes/FeatureServer/0/query'
EFFORTS = ('Easy', 'Moderate', 'Steep', 'Difficult descent', 'Strenuous')
OURS = ('gentle', 'moderate', 'steep', 'no_data')
STEP_M, REACH_M = 5.0, 12.0


def fetch() -> dict:
    from atlas.routing.authority import _get
    q = urllib.parse.urlencode({'where': '1=1', 'outFields': 'Name,Effort', 'f': 'geojson', 'outSR': 4326,
                                'resultRecordCount': 2000})
    return json.loads(_get(SERVICE + '?' + q))


def rate(graph, coords_list) -> str:
    """Our category for one rated path: steep or moderate when at least two samples say so."""
    grid = graph.__dict__.get('_grade_check_grid')
    if grid is None:
        grid = graph._grade_check_grid = SegmentGrid(cell=50.0)
        for el in graph.elements:
            if el.kind in ('footpath_side', 'mapped_path') and not el.join and el.line:
                grid.add_line(el.line, el.index)
    cats, total, covered = Counter(), 0, 0
    for coords in coords_list:
        line = graph.proj.line(coords)
        cum = cumulative(line)
        d = 0.0
        while d <= cum[-1]:
            p = point_at(line, cum, d)
            total += 1
            best = None
            for _, _, idx in grid.near(p, REACH_M):
                el = graph.elements[idx]
                loc = locate(el.line, el.cum, p)
                if loc.distance <= REACH_M and (best is None or loc.distance < best[0]):
                    best = (loc.distance, el, loc.along * el.scale)
            if best:
                el, along = best[1], best[2]
                gi = next((x for x in el.grades if x.a <= along <= x.b), None)
                if gi is not None and gi.category != 'no_data':
                    covered += 1
                    cats[gi.category] += 1
            d += STEP_M
    if covered < max(3, total / 2):
        return 'no_data'
    if cats['steep'] >= 2:
        return 'steep'
    return 'moderate' if cats['moderate'] + cats['steep'] >= 2 else 'gentle'


def compare(graph, doc: dict) -> dict:
    table: dict[str, Counter] = defaultdict(Counter)
    for f in doc.get('features', []):
        geom = f.get('geometry') or {}
        lines = geom.get('coordinates', []) if geom.get('type') == 'MultiLineString' else [geom.get('coordinates', [])]
        effort = (f.get('properties') or {}).get('Effort')
        if effort in EFFORTS and lines and lines[0]:
            table[effort][rate(graph, lines)] += 1
    hard = sum(table[e][c] for e in ('Steep', 'Difficult descent', 'Strenuous') for c in OURS if c != 'no_data')
    hard_hit = sum(table[e]['steep'] + table[e]['moderate'] for e in ('Steep', 'Difficult descent', 'Strenuous'))
    easy = sum(table['Easy'][c] for c in OURS if c != 'no_data')
    return {'source': graph.elevation_source,
            'table': {e: {c: table[e][c] for c in OURS} for e in EFFORTS},
            'council_steep_found_share': round(hard_hit / hard, 3) if hard else None,
            'council_easy_called_steep_share': round(table['Easy']['steep'] / easy, 3) if easy else None,
            'attribution': '© City of Sydney, Navability routes, CC BY 4.0'}


def render(result: dict) -> str:
    rows = ['council effort'.ljust(20) + ''.join(c.rjust(10) for c in OURS)]
    for e in EFFORTS:
        rows.append(e.ljust(20) + ''.join(str(result['table'][e][c]).rjust(10) for c in OURS))
    rows.append(f"\nSource: {result['source']}")
    rows.append(f"Council Steep/Difficult/Strenuous paths we rate moderate or steep: {result['council_steep_found_share']}")
    rows.append(f"Council Easy paths we rate steep: {result['council_easy_called_steep_share']}")
    return '\n'.join(rows)
