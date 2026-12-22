"""Build the footpath material map data from the local Maply dataset.

Reads, never writes, the tagger snapshot, the label files and shots.csv in the
main workspace, plus atlas/var/authority_sources.json. Writes generated files to
viz/public/data/ (gitignored: they are derived from the survey and stay local).

    python3 -I viz/scripts/build_data.py

Each footpath side is drawn 5 m off its segment's centreline. Along that line,
every survey photo owns the stretch closest to it (boundaries sit halfway
between neighbouring photos), so a change of material shows where it happens.
Ends are trimmed back from junctions so crossing sides do not knot together.
"""
from __future__ import annotations

import argparse
import csv
import json
import math
import os
import re
import subprocess
import sys
from collections import Counter, defaultdict
from pathlib import Path

JOB = 'city-of-sydney-divided-roads-fixed'
OFFSET_M = 5.0
TRIM_M = 4.0
SHARD = 1000  # photos per detail file, by photo index in the snapshot

# Map states, in draw order. A stretch has exactly one.
STATES = ('material', 'surface_not_recorded', 'no_footpath', 'not_observed')


def main_workspace() -> Path:
    common = subprocess.run(['git', 'rev-parse', '--path-format=absolute', '--git-common-dir'],
                            cwd=Path(__file__).parent, capture_output=True, text=True, check=True).stdout.strip()
    return Path(common).parent


class Local:
    """Equirectangular metres around the dataset centre; accurate to well under 0.1% here."""

    def __init__(self, lng0: float, lat0: float):
        self.lng0, self.lat0 = lng0, lat0
        self.kx = 111_320 * math.cos(math.radians(lat0))
        self.ky = 110_574

    def xy(self, lng, lat):
        return ((lng - self.lng0) * self.kx, (lat - self.lat0) * self.ky)

    def lnglat(self, x, y):
        return (round(self.lng0 + x / self.kx, 6), round(self.lat0 + y / self.ky, 6))


def cumulative(points):
    out = [0.0]
    for (ax, ay), (bx, by) in zip(points, points[1:]):
        out.append(out[-1] + math.hypot(bx - ax, by - ay))
    return out


def project(points, cum, p):
    """Distance along the polyline of the point nearest p."""
    best, along = math.inf, 0.0
    px, py = p
    for i, ((ax, ay), (bx, by)) in enumerate(zip(points, points[1:])):
        dx, dy = bx - ax, by - ay
        ll = dx * dx + dy * dy
        t = 0.0 if ll == 0 else max(0.0, min(1.0, ((px - ax) * dx + (py - ay) * dy) / ll))
        d = (ax + t * dx - px) ** 2 + (ay + t * dy - py) ** 2
        if d < best:
            best, along = d, cum[i] + t * math.sqrt(ll)
    return along


def substring(points, cum, a, b):
    """The polyline between distances a < b."""
    def at(s):
        for i in range(len(cum) - 1):
            if s <= cum[i + 1] or i == len(cum) - 2:
                span = cum[i + 1] - cum[i]
                t = 0.0 if span == 0 else max(0.0, min(1.0, (s - cum[i]) / span))
                (ax, ay), (bx, by) = points[i], points[i + 1]
                return (ax + t * (bx - ax), ay + t * (by - ay))
        return points[-1]
    out = [at(a)]
    out += [pt for pt, c in zip(points, cum) if a < c < b]
    out.append(at(b))
    return out


def offset(points, distance):
    """Offset a polyline sideways; positive = left of travel direction. Mitred joins, clamped."""
    if len(points) < 2:
        return points
    normals = []
    for (ax, ay), (bx, by) in zip(points, points[1:]):
        length = math.hypot(bx - ax, by - ay) or 1.0
        normals.append((-(by - ay) / length, (bx - ax) / length))
    out = []
    for i, (x, y) in enumerate(points):
        if i == 0:
            nx, ny = normals[0]
        elif i == len(points) - 1:
            nx, ny = normals[-1]
        else:
            (ax, ay), (bx, by) = normals[i - 1], normals[i]
            mx, my = ax + bx, ay + by
            ml = math.hypot(mx, my)
            if ml < 1e-6:
                nx, ny = bx, by
            else:
                mx, my = mx / ml, my / ml
                scale = min(2.0, 1.0 / max(0.5, mx * bx + my * by))
                nx, ny = mx * scale, my * scale
        out.append((x + nx * distance, y + ny * distance))
    return out


def unpack(packed):
    confidence = packed % 128
    packed //= 128
    visibility = packed % 8
    packed //= 8
    return packed // 32, packed % 32, visibility, None if confidence == 127 else confidence


def bearing(a, b):
    return math.degrees(math.atan2(b[0] - a[0], b[1] - a[1])) % 360


def main():
    root = main_workspace()
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('--data', type=Path, default=root / 'tagger' / 'data')
    parser.add_argument('--atlas-var', type=Path, default=root / 'atlas' / 'var')
    parser.add_argument('--out', type=Path, default=Path(__file__).resolve().parents[1] / 'public' / 'data')
    args = parser.parse_args()

    snapshots = sorted((args.data / 'accessibility').glob('*.json'), key=lambda p: p.stat().st_mtime)
    snapshots = [p for p in snapshots if not p.name.endswith('.meta.json')]
    if not snapshots:
        sys.exit(f'no snapshot in {args.data / "accessibility"}')
    snap = json.loads(snapshots[-1].read_text())
    job = args.data / 'jobs' / JOB
    print(f'snapshot {snapshots[-1].name}  generated {snap.get("generated_at")}')

    vocab = snap['vocabulary']
    tag_names, tag_values, kinds = vocab['tag_names'], vocab['tag_values'], vocab['kinds']
    surfaces = tag_values['surface']
    P, F, S = snap['photos'], snap['features'], snap['segments']
    statuses = vocab['status']
    n_photos = len(P['id'])

    # Choose one footpath section per photo: on the route first, then the most confident surface.
    tag_index = {name: i for i, name in enumerate(tag_names)}
    wanted = ('surface', 'texture', 'concrete_finish', 'route_relation', 'presence', 'path_type')
    best = {}
    hazards = Counter()
    for photo, kind, tags in zip(F['photo'], F['kind'], F['tags']):
        if kinds[kind] == 'hazard':
            hazards[photo] += 1
        if kinds[kind] != 'footpath_section':
            continue
        values, surface_conf = {}, -1
        for packed in tags:
            name, value, _, conf = unpack(packed)
            key = tag_names[name]
            if key in wanted:
                values[key] = tag_values[key][value]
                if key == 'surface':
                    surface_conf = conf if conf is not None else 0
        if values.get('presence') == 'absent' or values.get('route_relation') == 'beside_route':
            continue
        rank = (values.get('route_relation') == 'on_route', values.get('surface', 'unknown') != 'unknown', surface_conf)
        if photo not in best or rank > best[photo][0]:
            best[photo] = (rank, values)

    # Local frame.
    lngs = [c[0] for line in S['coordinates'] for c in line]
    lats = [c[1] for line in S['coordinates'] for c in line]
    frame = Local((min(lngs) + max(lngs)) / 2, (min(lats) + max(lats)) / 2)

    by_side = defaultdict(list)  # (segment, side) -> photos
    for i in range(n_photos):
        if P['segment'][i] >= 0 and P['side'][i] in (0, 1):
            by_side[(P['segment'][i], P['side'][i])].append(i)

    material_names = [s for s in surfaces if s != 'unknown']
    features, side_check = [], Counter()
    photo_state, photo_material, km = {}, {}, defaultdict(float)
    street_km = defaultdict(lambda: defaultdict(float))
    age_km = defaultdict(float)

    for (seg, side), photos in by_side.items():
        line = [frame.xy(*c) for c in S['coordinates'][seg]]
        cum = cumulative(line)
        length = cum[-1]
        if length < 1:
            continue
        sign = 1 if side == 0 else -1  # left of travel direction = positive offset
        along = sorted((project(line, cum, frame.xy(P['lng'][i], P['lat'][i])), i) for i in photos)
        trim = min(TRIM_M, length * 0.15)
        bounds = [trim] + [(a[0] + b[0]) / 2 for a, b in zip(along, along[1:])] + [length - trim]
        for k, (s, i) in enumerate(along):
            # Does the camera look to the side we think it does?
            if P['heading'][i] >= 0 and P['annotation'][i] == 1:
                local = substring(line, cum, max(0, s - 2), min(length, s + 2))
                seg_bearing = bearing(local[0], local[-1])
                expect = (seg_bearing - 90 * sign) % 360
                diff = abs((P['heading'][i] - expect + 180) % 360 - 180)
                side_check['agree' if diff < 60 else 'disagree'] += 1
            a, b = max(bounds[k], trim), min(bounds[k + 1], length - trim)
            if b - a < 0.5:
                continue
            piece = offset(substring(line, cum, a, b), OFFSET_M * sign)
            chosen = best.get(i)
            surface = chosen[1].get('surface') if chosen else None
            if P['annotation'][i] != 1:
                state = 'not_observed'
            elif P['footpath'][i] == vocab['presence'].index('absent'):
                state = 'no_footpath'
            elif surface and surface != 'unknown':
                state = 'material'
            else:
                state = 'surface_not_recorded'
            month = P['imagery_month'][i]
            year = month // 12 if month >= 0 else -1
            props = {
                's': STATES.index(state),
                'm': material_names.index(surface) if state == 'material' else -1,
                'y': year,
                'p': i,
            }
            if chosen and state == 'material':
                if chosen[1].get('texture') not in (None, 'unknown'):
                    props['t'] = tag_values['texture'].index(chosen[1]['texture'])
                if chosen[1].get('concrete_finish') not in (None, 'unknown'):
                    props['f'] = tag_values['concrete_finish'].index(chosen[1]['concrete_finish'])
            features.append({'type': 'Feature', 'properties': props,
                             'geometry': {'type': 'LineString', 'coordinates': [frame.lnglat(x, y) for x, y in piece]}})
            metres = b - a
            key = surface if state == 'material' else state
            km[key] += metres / 1000
            age_km[year] += metres / 1000
            street_km[snap['streets'][P['street'][i]]][key] += metres / 1000
            photo_state[i], photo_material[i] = state, surface

    args.out.mkdir(parents=True, exist_ok=True)
    write = lambda name, obj: (args.out / name).write_text(json.dumps(obj, separators=(',', ':')))
    write('stretches.geojson', {'type': 'FeatureCollection', 'features': features})

    # Authority points: stairs, lifts, signals.
    authority = json.loads((args.atlas_var / 'authority_sources.json').read_text())
    points = []
    for kind in ('stairs', 'lifts', 'signals'):
        for item in authority[kind]:
            props = {k: v for k, v in item.items() if k not in ('lng', 'lat')}
            props['layer'] = kind
            points.append({'type': 'Feature', 'properties': props,
                           'geometry': {'type': 'Point', 'coordinates': [item['lng'], item['lat']]}})
    write('authority.geojson', {'type': 'FeatureCollection', 'features': points,
                                'sources': authority['sources']})

    # Per-photo detail, sharded by survey point number, with evidence from the newest label file.
    shots = {}
    with open(job / 'shots.csv', newline='') as f:
        for row in csv.DictReader(f):
            shots[row['shot']] = row
    newest = {}
    for name in os.listdir(job / 'labels'):
        m = re.match(r'(P\d+-[LR]\d)_.+_(\d+)\.json$', name)
        if m and (m[1] not in newest or int(m[2]) > newest[m[1]][0]):
            newest[m[1]] = (int(m[2]), name)
    shards = defaultdict(dict)
    for i in photo_state:
        code = P['code'][i]
        shot = shots.get(code, {})
        detail = {
            'code': code,
            'street': snap['streets'][P['street'][i]],
            'side': vocab['sides'][P['side'][i]],
            'facing': shot.get('footpath'),
            'heading': P['heading'][i],
            'imagery': f'{P["imagery_month"][i] // 12}-{P["imagery_month"][i] % 12 + 1:02d}' if P['imagery_month'][i] >= 0 else None,
            'status': statuses[P['status'][i]],
            'state': photo_state[i],
            'image': shot.get('save_as', '').removeprefix('images/') or None,
            'hazards': hazards.get(i, 0),
        }
        if code in newest and P['annotation'][i] == 1:
            label = json.loads((job / 'labels' / newest[code][1]).read_text())
            detail['footpath'] = {k: label.get('footpath', {}).get(k) for k in ('value', 'evidence')}
            detail['features'] = [
                {'kind': feat.get('kind'), 'where': feat.get('location_description'),
                 'tags': {name: {'value': tag.get('value'), 'evidence': tag.get('evidence')}
                          for name, tag in (feat.get('tags') or {}).items()
                          if isinstance(tag, dict) and tag.get('value') not in (None, 'unknown')}}
                for feat in label.get('features') or []]
            detail['model'] = label.get('provenance', {}).get('model')
        shards[i // SHARD][str(i)] = detail
    (args.out / 'photos').mkdir(exist_ok=True)
    for shard, items in shards.items():
        write(f'photos/{shard}.json', items)

    summary = {
        'generated_from': snapshots[-1].name,
        'snapshot_generated_at': snap.get('generated_at'),
        'offset_m': OFFSET_M,
        'materials': material_names,
        'states': STATES,
        'textures': tag_values['texture'],
        'finishes': tag_values['concrete_finish'],
        'shard_size': SHARD,
        'stretches': len(features),
        'km': {k: round(v, 3) for k, v in sorted(km.items(), key=lambda kv: -kv[1])},
        'km_by_imagery_year': {str(k): round(v, 3) for k, v in sorted(age_km.items())},
        'streets': {name: {k: round(v, 3) for k, v in sorted(mix.items(), key=lambda kv: -kv[1])}
                    for name, mix in sorted(street_km.items())},
        'side_check': dict(side_check),
    }
    write('summary.json', summary)

    total = sum(km.values())
    print(f'{len(features):,} stretches, {total:,.1f} km of footpath side')
    for k, v in sorted(km.items(), key=lambda kv: -kv[1])[:14]:
        print(f'  {k:24s} {v:8.1f} km  {v / total:6.1%}')
    print('camera looks to the expected side:', dict(side_check))
    print('wrote', args.out)


if __name__ == '__main__':
    main()
