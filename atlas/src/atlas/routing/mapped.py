"""OpenStreetMap paths, crossings, kerbs and sidewalks joined into the side-aware graph.

Everything here is `mapped` evidence: what OpenStreetMap contributors drew, never a Maply
observation. It adds four things:

- **Mapped paths.** Footways, paths, pedestrian ways, footway crossings and (shared) cycleways
  that are not already atlas streets become `mapped_path` elements, split at shared nodes. A
  path end (or a node shared with a sidewalk) within `mapped_attach_m` of a street centreline is
  joined to the footpath side it lies on, at that point along the side, unless the straight join
  would cross another street. Steps and `wheelchair=no` ways are excluded (relaxed fallback only).
- **Mid-block crossings.** A mapped path that crosses a street centreline carries a crossing there,
  with its OSM crossing and kerb tags. It costs a crossing and is reported as an unverified crossing.
- **Junction crossings.** An OSM `highway=crossing` node near a junction, on the crossed arm, gives
  that crossing its mapped type and kerbs. Raised kerbs cost more; signalised or marked crossings with
  lowered or flush kerbs cost less. The crossing stays unverified.
- **Contradicted absences.** A footpath side excluded only because unflagged survey photos showed no
  footpath, where OSM maps a sidewalk along that side at every such photo, becomes eligible at a
  higher cost with a prominent warning, and those stretches count as uncertain.
"""
from __future__ import annotations

import math
from collections import Counter, defaultdict

from atlas.routing.evidence import Finding
from atlas.routing.geo import (SegmentGrid, cumulative, dist, gap_blocked, locate, offset, point_at,
                               point_segment_distance, segment_distance, substring)

UNPAVED = {'unpaved', 'gravel', 'fine_gravel', 'dirt', 'earth', 'grass', 'sand', 'ground', 'compacted', 'woodchips',
           'mud', 'pebblestone', 'rock', 'grass_paver', 'stepping_stones'}
ROUGH = {'bad', 'very_bad', 'horrible', 'very_horrible', 'impassable'}
KERB_ORDER = ('raised', 'rolled', 'yes', 'regular', 'lowered', 'flush', 'no')   # worst first


def _layered(tags: dict) -> bool:
    return (tags.get('bridge') not in (None, 'no') or tags.get('tunnel') not in (None, 'no')
            or tags.get('layer') not in (None, '0') or tags.get('covered') == 'yes' and tags.get('level') is not None)


def _keep(way: dict, street_ids: set) -> str | None:
    """'path', 'sidewalk' or None (not used)."""
    t = way['tags']
    hw = t.get('highway')
    if way['way_id'] in street_ids or t.get('area') == 'yes':
        return None
    # Indoor ways are kept only as walkable passages (arcades, stations); they carry an indoor warning.
    if indoor(t) and hw not in ('corridor', 'footway', 'pedestrian', 'steps'):
        return None
    if t.get('access') in ('private', 'no') or t.get('foot') in ('no', 'private'):
        return None
    if hw == 'cycleway' and t.get('foot') not in ('yes', 'designated', 'permissive'):
        return None
    if t.get('footway') == 'sidewalk':
        return 'sidewalk'
    return 'path'


def indoor(tags: dict) -> bool:
    return tags.get('highway') == 'corridor' or tags.get('indoor') not in (None, 'no')


def worst_kerb(values) -> str | None:
    values = [v for v in values if v]
    if not values:
        return None
    known = [v for v in values if v in KERB_ORDER]
    return min(known, key=KERB_ORDER.index) if known else values[0]


def crossing_facts(node_id: int | None, node_tags: dict, way_tags: dict | None = None, kerbs=()) -> dict:
    tags = {**(way_tags or {}), **node_tags}
    crossing = tags.get('crossing')
    sig = tags.get('crossing:signals')
    if crossing == 'traffic_signals' or sig == 'yes':
        signals = True
    elif sig == 'no' or crossing in ('uncontrolled', 'unmarked', 'zebra', 'marked'):
        signals = False
    else:
        signals = None
    return {'source': 'openstreetmap', 'osm_node_id': node_id, 'crossing': crossing,
            'kerb': worst_kerb([tags.get('kerb'), *kerbs]), 'tactile_paving': tags.get('tactile_paving'),
            'signals': signals}


def apply(g, doc: dict) -> None:
    policy = g.policy
    proj = g.proj
    node_tags = {n['node_id']: n['tags'] for n in doc.get('nodes', [])}
    paths, sidewalks = [], []
    for w in doc.get('ways', []):
        kind = _keep(w, g.designator.way_ids)
        if kind == 'path':
            paths.append(w)
        elif kind == 'sidewalk':
            sidewalks.append(w)
    stats = Counter()

    # --- contradicted absences (before anything joins the footpath sides) ------------------
    walk_grid = SegmentGrid(cell=25.0)
    for w in sidewalks:
        walk_grid.add_line(proj.line(w['coords']), w['way_id'])
    for piece in g.pieces.values():
        for el in piece['elements'].values():
            if el.excluded == ['footpath_absent'] and _contradicted(el, piece, walk_grid, policy):
                el.excluded = []
                el.contradicted = True
                el.penalty = policy.contradicted_absent_multiplier
                stats['contradicted_absent_sides'] += 1
                for ro in el.observations:
                    if ro.facts.footpath == 'absent' and not ro.facts.flagged:
                        el.findings.append((ro, Finding(
                            'footpath_absent_contradicted', 'prominent',
                            'A survey photo showed no footpath here, but OpenStreetMap maps a footpath on this side. '
                            'Treat it as uncertain.')))
                        for iv in el.intervals:
                            if iv.a - 1e-6 <= ro.along <= iv.b + 1e-6 and iv.evidence == 'observed':
                                iv.evidence = 'uncertain'

    # --- junction crossings from OSM crossing nodes ------------------------------------------
    crossing_ways = defaultdict(list)       # node id -> crossing ways through it
    for w in paths:
        if w['tags'].get('footway') == 'crossing':
            for n in w['nodes']:
                crossing_ways[n].append(w)
    cgrid = SegmentGrid(cell=25.0)
    for n in doc.get('nodes', []):
        if n['tags'].get('highway') == 'crossing' and n['tags'].get('crossing') != 'no':
            p = proj.xy(n['lng'], n['lat'])
            cgrid.add_line([p, p], n)
    for el in g.elements:
        if el.kind not in ('crossing', 'shared_surface_transition') or el.edge is None:
            continue
        piece = g.pieces[el.edge.id]
        q = g.node_xy[el.node_id]
        best = None
        for a, _, n in cgrid.near(q, policy.osm_crossing_reach_m):
            if dist(a, q) > policy.osm_crossing_reach_m:
                continue
            loc = locate(piece['line'], piece['cum'], a)
            from_end = loc.along if el.arm_at_start else piece['cum'][-1] - loc.along
            if loc.distance <= policy.osm_crossing_arm_m and from_end <= policy.osm_crossing_reach_m:
                if best is None or dist(a, q) < best[0]:
                    best = (dist(a, q), n, a)
        if best is None:
            continue
        _, n, a = best
        kerbs = [node_tags.get(m, {}).get('kerb') for w in crossing_ways.get(n['node_id'], ())
                 for m in (w['nodes'][0], w['nodes'][-1])]
        way_tags = crossing_ways[n['node_id']][0]['tags'] if crossing_ways.get(n['node_id']) else None
        facts = crossing_facts(n['node_id'], n['tags'], way_tags, kerbs)
        facts['at'] = proj.lnglat(*a)
        el.mapped = facts
        stats['junction_crossings_mapped'] += 1
        if el.kind == 'crossing':
            el.cost_flat = crossing_penalty_for(policy, facts)

    if not paths:
        g.osm_stats = dict(stats)
        return

    # --- mapped path network --------------------------------------------------------------------
    use = Counter(n for w in paths for n in w['nodes'])
    touch = Counter(n for w in paths + sidewalks for n in w['nodes'])
    xy = {}
    for w in paths:
        for n, c in zip(w['nodes'], w['coords']):
            xy[n] = proj.xy(c[0], c[1])
    candidates = set()
    for w in paths:
        ends = (w['nodes'][0], w['nodes'][-1])
        layered = _layered(w['tags'])
        for n in w['nodes']:
            if n in ends or (touch[n] >= 2 and not layered):
                candidates.add(n)
    attached: dict[int, list[tuple]] = {}
    for n in candidates:
        hit = _attach_point(g, xy[n])
        if hit is not None:
            attached[n] = hit
    split = {n for n in xy if use[n] >= 2} | set(attached)
    for w in paths:
        split.update((w['nodes'][0], w['nodes'][-1]))
    corner_of = {n: g.new_corner(xy[n]) for n in split}

    for w in paths:
        t = w['tags']
        hw = t.get('highway')
        reasons = []
        if hw == 'steps':
            reasons.append('mapped_steps')
        if t.get('wheelchair') == 'no':
            reasons.append('mapped_wheelchair_no')
        unpaved = t.get('surface') in UNPAVED or t.get('smoothness') in ROUGH
        start = 0
        for i in range(1, len(w['nodes'])):
            if w['nodes'][i] not in split and i < len(w['nodes']) - 1:
                continue
            ids = w['nodes'][start:i + 1]
            coords = w['coords'][start:i + 1]
            start = i
            line = [xy[n] for n in ids]
            cum = cumulative(line)
            if cum[-1] <= 0.01:
                continue
            el = _mapped_element(g, corner_of[ids[0]], corner_of[ids[-1]], line, cum, coords, w, reasons, unpaved)
            lifts = [(cum[k], n) for k, n in enumerate(ids) if node_tags.get(n, {}).get('highway') == 'elevator']
            if lifts:
                from atlas.routing.authority import Note
                el.notes = [Note('mapped_lift', 'prominent', along, 0.0, f'osm-node-{n}', g.proj.lnglat(*xy[n]),
                                 'OpenStreetMap maps a lift on this path. Lifts can be out of service or closed; '
                                 'Maply has not checked it.') for along, n in lifts]
                stats['pieces_with_mapped_lifts'] += 1
            if not _layered(t):
                el.path_crossings = _street_crossings(g, el, t, node_tags, ids)
                stats['midblock_crossings'] += len(el.path_crossings)
            g.elements.append(el)
            if not el.excluded:
                g.mapped_grid.add_line(line, el.index)

    # --- joins from OSM nodes to footpath sides or junction corners -------------------------
    way_of = {}
    for w in paths:
        for n in w['nodes']:
            way_of.setdefault(n, w)
    for n, hits in attached.items():
        way = way_of[n]
        for target, p_on, shown in hits:
            if target[0] == 'side':
                _, fel, along = target
                corner = g.new_corner(p_on)
                if not fel.attachments:
                    fel.attachments = []
                fel.attachments.append((along, corner))
                stats['joins_to_footpath_sides'] += 1
            else:
                corner = target[1]
                stats['joins_to_corners'] += 1
            line = [xy[n], shown]
            cum = cumulative(line)
            el = _mapped_element(g, corner_of[n], corner, line, cum, None, way, [], False)
            el.join = True
            g.elements.append(el)
    g.__dict__.pop('_way_shared', None)
    stats['osm_paths'] = len(paths)
    stats['osm_sidewalks'] = len(sidewalks)
    g.osm_stats = dict(stats)


def crossing_penalty_for(policy, facts) -> float:
    from atlas.routing.graph import crossing_penalty
    return crossing_penalty(policy, facts)


MAPPED_TAGS = ('highway', 'footway', 'surface', 'smoothness', 'width', 'incline', 'wheelchair', 'name', 'crossing',
               'kerb', 'tactile_paving', 'indoor', 'level')


def _mapped_element(g, u, v, line, cum, coords, way, reasons, unpaved):
    from atlas.routing.graph import Element
    # One tag dict, id list and reason list per way, shared by all of its pieces and joins.
    cache = g.__dict__.setdefault('_way_shared', {})
    shared = cache.get(way['way_id'])
    if shared is None:
        t = way['tags']
        shared = cache[way['way_id']] = ({k: t.get(k) for k in MAPPED_TAGS}, (way['way_id'],), tuple(reasons))
    tags, ids, excluded = shared
    if not reasons:
        excluded = ()
    return Element(index=len(g.elements), kind='mapped_path', u=u, v=v, length_m=cum[-1], excluded=excluded,
                   street_name=tags['name'], osm_way_ids=ids, line=line, cum=cum, scale=1.0,
                   unit=g.policy.mapped_unpaved_multiplier if unpaved else g.policy.mapped_multiplier,
                   mapped=tags, coords=coords)


def _attach_point(g, p) -> list[tuple] | None:
    """Where an OSM node joins the street network: [(('side', element, metres) | ('corner', id), point, shown)]."""
    policy = g.policy
    best = None
    for _, _, eid in g.piece_grid.near(p, policy.mapped_attach_m):
        piece = g.pieces[eid]
        loc = locate(piece['line'], piece['cum'], p)
        if loc.distance > policy.mapped_attach_m or loc.distance < 1.0:
            continue
        if best is None or loc.distance < best[1].distance:
            best = (eid, loc)
    if best is None:
        return None
    eid, loc = best
    if gap_blocked(p, loc.point, ((a, b) for a, b, e in g.piece_grid.along(p, loc.point) if e != eid)):
        return None
    piece = g.pieces[eid]
    if loc.clamped:
        e = piece['edge']
        node = e.source if loc.along <= 1e-6 else e.target
        ends, corners, q = g.node_street_ends[node], g.node_corners[node], g.node_xy[node]
        if len(ends) == 1:
            side = 'left' if loc.cross > 0 else 'right'
            chosen = corners[0] if side == 'left' else corners[1]
        else:
            chosen = corners[g._sector(ends, math.atan2(p[1] - q[1], p[0] - q[0]))]
        return [(('corner', chosen), q, q)]
    side = 'left' if loc.cross > 0 else 'right'
    el = piece['elements'][side]
    around = substring(el.line, el.cum, max(loc.along - 0.5, 0), min(loc.along + 0.5, el.cum[-1]))
    shown_line = offset(around, g.policy.display_offset_m if side == 'left' else -g.policy.display_offset_m)
    shown = ((shown_line[0][0] + shown_line[-1][0]) / 2, (shown_line[0][1] + shown_line[-1][1]) / 2)
    return [(('side', el, loc.along * el.scale), loc.point, shown)]


def _street_crossings(g, el, tags, node_tags, ids) -> list[tuple]:
    """Where a mapped path crosses a street centreline: (metres along, street, xy, OSM facts).

    A path counts as crossing a street piece when it touches or crosses one of the piece's segments
    and its two ends lie on opposite sides of that segment's line. OSM often places the crossing
    node exactly on the road, so touching at a vertex counts.
    """
    out, seen = [], set()
    first, last = el.line[0], el.line[-1]
    for i, (a, b) in enumerate(zip(el.line, el.line[1:])):
        for s1, s2, eid in g.piece_grid.along(a, b):
            if eid in seen or segment_distance(a, b, s1, s2) > 1e-6:
                continue
            if _orient(s1, s2, first) * _orient(s1, s2, last) >= 0:
                continue
            seen.add(eid)
            d = (b[0] - a[0]) * (s2[1] - s1[1]) - (b[1] - a[1]) * (s2[0] - s1[0])
            t = 0.0 if d == 0 else ((s1[0] - a[0]) * (s2[1] - s1[1]) - (s1[1] - a[1]) * (s2[0] - s1[0])) / d
            t = min(max(t, 0.0), 1.0)
            at = (a[0] + t * (b[0] - a[0]), a[1] + t * (b[1] - a[1]))
            # The crossing node on this way, if one is mapped, else the way's own crossing tags.
            kerbs = [node_tags.get(ids[0], {}).get('kerb'), node_tags.get(ids[-1], {}).get('kerb')]
            node_id = next((n for n in ids if node_tags.get(n, {}).get('highway') == 'crossing'), None)
            facts = crossing_facts(node_id, node_tags.get(node_id, {}) if node_id else {}, tags, kerbs)
            facts['at'] = g.proj.lnglat(*at)
            out.append((el.cum[i] + t * (el.cum[i + 1] - el.cum[i]), g.pieces[eid]['street_name'], at, facts))
    out.sort(key=lambda x: x[0])
    return out


def _orient(a, b, c) -> float:
    return (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0])


def _contradicted(el, piece, walk_grid, policy) -> bool:
    absent = [ro for ro in el.observations if ro.facts.footpath == 'absent' and not ro.facts.flagged]
    if not absent:
        return False
    line, cum = piece['line'], piece['cum']
    total = cum[-1]
    want = 1 if el.side == 'left' else -1
    for ro in absent:
        for d in (-5.0, 0.0, 5.0):
            along = min(max(ro.along / el.scale + d, 0.0), total)
            p = point_at(line, cum, along)
            q = point_at(line, cum, min(along + 1.0, total)) if along + 1.0 <= total else point_at(line, cum, max(along - 1.0, 0))
            hx, hy = (q[0] - p[0], q[1] - p[1]) if along + 1.0 <= total else (p[0] - q[0], p[1] - q[1])
            norm = math.hypot(hx, hy) or 1.0
            hx, hy = hx / norm, hy / norm
            ok = False
            for a, b, _ in walk_grid.near(p, policy.sidewalk_match_m):
                if point_segment_distance(p, a, b) > policy.sidewalk_match_m:
                    continue
                sx, sy = b[0] - a[0], b[1] - a[1]
                sl = math.hypot(sx, sy) or 1.0
                if abs(hx * sx / sl + hy * sy / sl) < math.cos(math.radians(30)):
                    continue
                mx, my = (a[0] + b[0]) / 2 - p[0], (a[1] + b[1]) / 2 - p[1]
                cross = hx * my - hy * mx
                if cross * want > 0.5:
                    ok = True
                    break
            if not ok:
                return False
    return True
