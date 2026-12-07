"""Endpoint matching, bounded shortest-path search and the route preview response."""
from __future__ import annotations

import heapq
import math
import time
from collections import defaultdict
from dataclasses import dataclass, field

from atlas.routing import grade as grade_model
from atlas.routing.evidence import KERB_KEYS, SLOPE_CATEGORIES
from atlas.routing.geo import EARTH_R, XY, dist, gap_blocked, locate, offset, segments_cross, substring
from atlas.routing.graph import Element, Graph
from atlas.routing.policy import API_VERSION, LIMITS

SLOPE_SCHEMA = {'footpath': ('longitudinal', 'cross'), 'driveway': ('longitudinal', 'cross'),
                'kerb_ramp': ('slope', 'longitudinal', 'cross'), 'crossing': ('longitudinal', 'cross')}
MAX_WARNINGS = 300


class RouteError(Exception):
    def __init__(self, status: int, code: str, message: str, details: dict | None = None):
        super().__init__(message)
        self.status, self.code, self.message, self.details = status, code, message, details or {}


class Cancelled(Exception):
    pass


@dataclass
class Candidate:
    which: str
    element: Element | None          # footpath side element, or None for a corner
    corner: int | None
    along: float                     # metres along the element
    gap_m: float
    matched: XY
    requested: XY
    side_ambiguous: bool
    street_name: str | None = None
    side: str | None = None
    facing: str | None = None
    centre_m: float = 0.0            # distance from the point to the street centreline (or node)
    extended: bool = False           # found by extended matching, not the strict nearest-side match
    crossed_streets: list[str] = field(default_factory=list)   # streets the straight gap crosses
    extra_cost: float = 0.0          # route-choice cost on top of gap_weight * gap_m


@dataclass
class Step:
    element: Element | None
    a: float
    b: float
    reverse: bool = False             # for flat elements: traversed v -> u


def _r(x):
    return None if x is None else round(x, 1)


def haversine(a: tuple[float, float], b: tuple[float, float]) -> float:
    (lng1, lat1), (lng2, lat2) = a, b
    p1, p2 = math.radians(lat1), math.radians(lat2)
    h = math.sin((p2 - p1) / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(math.radians(lng2 - lng1) / 2) ** 2
    return 2 * EARTH_R * math.asin(math.sqrt(min(1.0, h)))


GRADE_KEYS = ('gentle_m', 'moderate_m', 'steep_m', 'no_data_m')
PROBLEM_TEXT = {'footpath_absent': 'no footpath', 'footpath_ends': 'the footpath ending',
                'fixed_barrier': 'a fixed barrier or steps', 'fixed_barrier_flagged': 'a fixed barrier or steps',
                'mapped_steps': 'steps (mapped in OpenStreetMap)',
                'mapped_wheelchair_no': 'a path mapped as not wheelchair accessible',
                'steps_reported_nearby': 'steps near this junction', 'steps_reported_nearby_flagged': 'steps near this junction'}


def problem_message(reasons) -> str:
    what = ' and '.join(sorted({PROBLEM_TEXT.get(r, r.replace('_', ' ')) for r in reasons}))
    return (f'Survey data shows {what} here. No route avoids it, so this preview goes this way. '
            'Treat this part as likely impassable until someone checks it.')


def crossing_message(street: str | None, mapped: dict | None) -> str:
    name = street or 'an unnamed street'
    if not mapped:
        return f'Crossing {name}: the crossing point, kerb ramps and kerb heights are not known.'
    tfnsw_signal = mapped.get('signals_source') == 'transport_for_nsw'
    junction = (mapped.get('intersection_signals') or {}).get('source') == 'transport_for_nsw'
    if mapped.get('source') != 'openstreetmap':
        # Only government registers know this crossing.
        if tfnsw_signal:
            return (f'Crossing {name}: Transport for NSW lists pedestrian signals here. Not checked by Maply; '
                    'kerb ramps and kerb heights are not known.')
        if junction:
            return (f'Crossing {name}: Transport for NSW lists traffic signals at this intersection, but not which '
                    'crossings have pedestrian signals. Kerb ramps and kerb heights are not known.')
        return f'Crossing {name}: the crossing point, kerb ramps and kerb heights are not known.'
    kind = {'traffic_signals': 'a signalised crossing', 'marked': 'a marked crossing', 'zebra': 'a zebra crossing',
            'uncontrolled': 'a marked crossing', 'unmarked': 'an unmarked crossing'}.get(mapped.get('crossing'), 'a crossing')
    if mapped.get('signals') is True and kind == 'a crossing':
        kind = 'a signalised crossing'
    kerb = f' with {mapped["kerb"]} kerbs' if mapped.get('kerb') else ''
    also = ''
    if tfnsw_signal:
        also = ' Transport for NSW lists pedestrian signals here.'
    elif junction and mapped.get('signals') is not True:
        also = ' Transport for NSW lists traffic signals at this intersection.'
    return (f'Crossing {name}: mapped in OpenStreetMap as {kind}{kerb}.{also} Not checked by Maply; '
            'kerb ramps and kerb heights are not known.')


def note_warnings(warn, el, lo: float, hi: float, leg: int):
    """Stairs and lifts that government registers record near the traversed stretch [lo, hi]."""
    for n in el.notes:
        if lo - n.reach <= n.along <= hi + n.reach:
            warn(n.code, n.severity, leg, n.at, None, n.message, key=(n.code, n.ref))


def _grade_acc() -> dict:
    return {'max_pct': None, **dict.fromkeys(GRADE_KEYS, 0.0)}


def _add_grade(acc: dict, el, lo: float, hi: float):
    covered = 0.0
    for gi in el.grades:
        overlap = min(hi, gi.b) - max(lo, gi.a)
        if overlap > 0:
            covered += overlap
            acc[gi.category + '_m'] += overlap
            if gi.pct is not None and gi.category != 'no_data':
                acc['max_pct'] = gi.pct if acc['max_pct'] is None else max(acc['max_pct'], gi.pct)
    if hi - lo - covered > 1e-6:
        acc['no_data_m'] += hi - lo - covered


def _grade_out(acc: dict) -> dict:
    return {'max_pct': acc['max_pct'], **{k: _r(acc[k]) for k in GRADE_KEYS}}


class Router:
    def __init__(self, graph: Graph, timeout_s: float = 3.0, max_settled: int = 2_000_000):
        self.g, self.policy = graph, graph.policy
        self.timeout_s, self.max_settled = timeout_s, max_settled

    # -------------------------------------------------------------- matching

    def candidates(self, which: str, lng: float, lat: float, relaxed: bool = False) -> list[Candidate]:
        g, policy = self.g, self.policy
        if not g.in_coverage(lng, lat):
            raise RouteError(422, 'outside_coverage', f'The {which} is outside the surveyed area.', {'which': which})
        p = g.proj.xy(lng, lat)
        seen, any_near, excluded_near, found = set(), False, False, []
        nearest_excluded = math.inf
        excluded_reasons: set[str] = set()
        for _, _, edge_id in g.piece_grid.near(p, policy.snap_max_m):
            if edge_id in seen:
                continue
            seen.add(edge_id)
            piece = g.pieces[edge_id]
            loc = locate(piece['line'], piece['cum'], p)
            if loc.distance > policy.snap_max_m:
                continue
            any_near = True
            if self._gap_crosses_street(p, loc.point, edge_id):
                excluded_near = True
                continue
            if loc.clamped:
                found.extend(self._corner_candidates(which, p, piece, loc, relaxed))
                continue
            sides = ['left', 'right'] if loc.distance < policy.side_ambiguous_m else ['left' if loc.cross > 0 else 'right']
            for side in sides:
                el = piece['elements'][side]
                if el.excluded and not relaxed:
                    excluded_near = True
                    nearest_excluded = min(nearest_excluded, loc.distance)
                    excluded_reasons.update(el.excluded)
                    continue
                shown = offset(substring(el.line, el.cum, max(loc.along - 0.5, 0), min(loc.along + 0.5, el.cum[-1])),
                               policy.display_offset_m if side == 'left' else -policy.display_offset_m)
                matched = ((shown[0][0] + shown[-1][0]) / 2, (shown[0][1] + shown[-1][1]) / 2)
                found.append(Candidate(which, el, None, loc.along * el.scale, dist(p, matched), matched, p,
                                       len(sides) == 2, el.street_name, side, el.facing, loc.distance))
        found.extend(self._mapped_candidates(which, p, policy.snap_max_m, relaxed, strict=True))
        if found:
            any_near = True
        # Never bypass an excluded footpath beside the point by matching to one farther away.
        found = [c for c in found if c.centre_m <= nearest_excluded + policy.excluded_bypass_m]
        if not found:
            if not any_near:
                raise RouteError(422, 'too_far_from_network', f'No surveyed street within {policy.snap_max_m:g} m of the {which}.',
                                 {'which': which, 'max_m': policy.snap_max_m})
            raise RouteError(422, 'no_eligible_footpath_nearby',
                             f'Footpath near the {which} is excluded, or reachable only across a street.',
                             {'which': which, 'max_m': policy.snap_max_m, 'excluded_nearby': excluded_near,
                              'excluded_reasons': sorted(excluded_reasons)})
        found.sort(key=lambda c: (c.gap_m, c.element.index if c.element else -1, c.corner or -1))
        return found[:8]

    def _mapped_candidates(self, which: str, p, reach: float, relaxed: bool, strict: bool) -> list[Candidate]:
        """Points on OpenStreetMap paths. A strict match must not cross a street to reach the path."""
        g, policy = self.g, self.policy
        best: dict[int, Candidate] = {}
        for _, _, idx in g.mapped_grid.near(p, reach):
            if idx in best:
                continue
            el = g.elements[idx]
            if el.excluded and not relaxed:
                continue
            loc = locate(el.line, el.cum, p)
            if loc.distance > reach:
                continue
            crossed = self._streets_crossed(p, loc.point)
            if strict and (crossed or self._gap_crosses_street(p, loc.point, -1)):
                continue
            extra = policy.mapped_match_penalty_m
            if not strict:
                extra += policy.crossing_penalty_m * len(crossed) + policy.reach_penalty_m
            best[idx] = Candidate(which, el, None, loc.along, loc.distance, loc.point, p, False, el.street_name, None,
                                  None, loc.distance, extended=not strict, crossed_streets=crossed if not strict else [],
                                  extra_cost=extra)
        return list(best.values())

    def _corner_candidates(self, which, p, piece, loc, relaxed=False) -> list[Candidate]:
        """The point lies beyond a street end: match it to the corner whose angle contains it."""
        g = self.g
        e = piece['edge']
        node = e.source if loc.along <= 1e-6 else e.target
        ends = g.node_street_ends[node]
        corners = g.node_corners[node]
        q = g.node_xy[node]
        if len(ends) == 1:
            chosen = list(corners)          # beyond a dead end: both sides, flagged ambiguous
        else:
            angle = math.atan2(p[1] - q[1], p[0] - q[0])
            chosen = [corners[g._sector(ends, angle)]]
        out = []
        for c in chosen:
            if not g.adj.get(c) and not (relaxed and g.adj_excluded.get(c)):
                continue
            out.append(Candidate(which, None, c, 0.0, dist(p, q), q, p, len(chosen) > 1,
                                 piece['street_name'], None, None, dist(p, q)))
        return out

    def extended_candidates(self, which: str, lng: float, lat: float, relaxed: bool = False) -> list[Candidate]:
        """The nearest eligible footpath sides within reach_max_m, on either side of any street.

        Used only when strict matching finds nothing, or nothing connected. The straight gap may cross
        streets; each crossed street is named and costs a crossing, and the gap is never assessed.
        """
        g, policy = self.g, self.policy
        p = g.proj.xy(lng, lat)
        best: dict[int, Candidate] = {}
        seen = set()
        for _, _, edge_id in g.piece_grid.near(p, policy.reach_max_m):
            if edge_id in seen:
                continue
            seen.add(edge_id)
            piece = g.pieces[edge_id]
            loc = locate(piece['line'], piece['cum'], p)
            if loc.distance > policy.reach_max_m:
                continue
            for side in ('left', 'right'):
                el = piece['elements'][side]
                if el.excluded and not relaxed:
                    continue
                total = el.cum[-1]
                shown = offset(substring(el.line, el.cum, max(loc.along - 0.5, 0), min(loc.along + 0.5, total)),
                               policy.display_offset_m if side == 'left' else -policy.display_offset_m)
                matched = ((shown[0][0] + shown[-1][0]) / 2, (shown[0][1] + shown[-1][1]) / 2)
                gap = dist(p, matched)
                if gap > policy.reach_max_m:
                    continue
                crossed = self._streets_crossed(p, matched)
                cost = policy.gap_weight * gap + policy.crossing_penalty_m * len(crossed) + policy.reach_penalty_m
                c = Candidate(which, el, None, loc.along * el.scale, gap, matched, p, False, el.street_name, side,
                              el.facing, loc.distance, extended=True, crossed_streets=crossed, extra_cost=cost - policy.gap_weight * gap)
                if el.index not in best or cost < best[el.index].extra_cost + policy.gap_weight * best[el.index].gap_m:
                    best[el.index] = c
        for c in self._mapped_candidates(which, p, policy.reach_max_m, relaxed, strict=False):
            if c.element.index not in best:
                best[c.element.index] = c
        ranked = sorted(best.values(), key=lambda c: (c.extra_cost + policy.gap_weight * c.gap_m, c.element.index))
        main = g.main_component_all if relaxed else g.main_component
        comp = g.component_all if relaxed else g.component_eligible
        in_main = [c for c in ranked if comp[c.element.u] == main]
        out = ranked[:8]
        out += [c for c in in_main[:4] if all(c is not o for o in out)]
        return out

    def _streets_crossed(self, p: XY, q: XY) -> list[str]:
        names: dict[int, str] = {}
        for a, b, edge_id in self.g.piece_grid.along(p, q):
            if edge_id not in names and segments_cross(p, q, a, b):
                names[edge_id] = self.g.pieces[edge_id]['street_name'] or 'an unnamed street'
        return sorted(set(names.values()))

    def _gap_crosses_street(self, p: XY, q: XY, own_edge: int) -> bool:
        return gap_blocked(p, q, ((a, b) for a, b, edge_id in self.g.piece_grid.along(p, q) if edge_id != own_edge))

    # ---------------------------------------------------------------- search

    def route(self, origin: tuple[float, float], destination: tuple[float, float], cancel=None) -> dict:
        try:
            return self._route(origin, destination, cancel)
        except RouteError as e:
            if e.code in ('outside_coverage', 'too_far_from_network', 'no_eligible_footpath_nearby', 'no_route'):
                e.details['straight_line_m'] = round(haversine(origin, destination), 1)
            raise

    def _route(self, origin, destination, cancel) -> dict:
        g, policy = self.g, self.policy
        start = time.monotonic()
        po, pd = g.proj.xy(*origin), g.proj.xy(*destination)
        if dist(po, pd) < 5.0:
            raise RouteError(422, 'same_location', 'The origin and destination are the same place.',
                             {'distance_m': round(dist(po, pd), 1)})
        strict_o = strict_d = None
        errors = []
        try:
            strict_o = self.candidates('origin', *origin)
        except RouteError as e:
            errors.append(e)
        try:
            strict_d = self.candidates('destination', *destination)
        except RouteError as e:
            errors.append(e)
        for e in errors:
            if e.code == 'outside_coverage':
                raise e
        if not errors:
            try:
                return self._search(strict_o, strict_d, start, cancel)
            except RouteError as e:
                if e.code != 'no_route':
                    raise
                errors.append(e)
        first_error = self._first(errors)
        if policy.reach_max_m > 0:
            # Extended matching: keep any strict candidates, add the nearest eligible footpath within reach.
            ext_o = self.extended_candidates('origin', *origin)
            ext_d = self.extended_candidates('destination', *destination)
            if ext_o and ext_d:
                try:
                    return self._search((strict_o or []) + ext_o, (strict_d or []) + ext_d, start, cancel)
                except RouteError as e:
                    if e.code != 'no_route':
                        raise
                    first_error = e
            else:
                which = 'origin' if not ext_o else 'destination'
                first = next((e for e in errors if e.details.get('which') == which), None)
                if first is not None and first.code in ('too_far_from_network', 'no_eligible_footpath_nearby'):
                    first.details['max_m'] = float(policy.reach_max_m)
                    first.message = (f'No usable footpath within {policy.reach_max_m:g} m of the {which}.'
                                     if first.code == 'too_far_from_network' else
                                     f'Every footpath within {policy.reach_max_m:g} m of the {which} is excluded.')
                    first_error = first
        if not policy.relaxed_fallback:
            raise first_error
        # Last resort: go through footpath the survey excluded, marking every such stretch.
        try:
            rel_o = self._relaxed_candidates('origin', origin)
            rel_d = self._relaxed_candidates('destination', destination)
        except RouteError:
            raise first_error from None
        if not rel_o or not rel_d:
            raise first_error
        try:
            return self._search(rel_o, rel_d, start, cancel, relaxed=True)
        except RouteError as e:
            if e.code == 'route_timeout':
                raise
            raise first_error from None

    @staticmethod
    def _first(errors: list[RouteError]) -> RouteError:
        return errors[0]

    def _relaxed_candidates(self, which, point) -> list[Candidate]:
        out = []
        try:
            out += self.candidates(which, *point, relaxed=True)
        except RouteError as e:
            if e.code == 'outside_coverage':
                raise
        if self.policy.reach_max_m > 0:
            out += self.extended_candidates(which, *point, relaxed=True)
        return out

    def _search(self, origins: list[Candidate], destinations: list[Candidate], start: float, cancel,
                relaxed: bool = False) -> dict:
        g, policy = self.g, self.policy
        S, T = -1, -2
        out_links: dict[int, list] = defaultdict(list)   # node -> [(target, cost, step)]
        start_links = []
        for c in origins:
            w = policy.gap_weight * c.gap_m + c.extra_cost
            if c.element is None:
                start_links.append((c.corner, w, None, c))
            else:
                el = c.element
                start_links.append((el.u, w + el.cost_between(policy, c.along, 0), Step(el, c.along, 0), c))
                start_links.append((el.v, w + el.cost_between(policy, c.along, el.length_m), Step(el, c.along, el.length_m), c))
                for t, corner in el.attachments:
                    start_links.append((corner, w + el.cost_between(policy, c.along, t), Step(el, c.along, t), c))
        for c in destinations:
            w = policy.gap_weight * c.gap_m + c.extra_cost
            if c.element is None:
                out_links[c.corner].append((T, w, None, c))
            else:
                el = c.element
                out_links[el.u].append((T, w + el.cost_between(policy, 0, c.along), Step(el, 0, c.along), c))
                out_links[el.v].append((T, w + el.cost_between(policy, el.length_m, c.along), Step(el, el.length_m, c.along), c))
                for t, corner in el.attachments:
                    out_links[corner].append((T, w + el.cost_between(policy, t, c.along), Step(el, t, c.along), c))
        for co in origins:
            for cd in destinations:
                if co.element is not None and co.element is cd.element:
                    el = co.element
                    cost = (policy.gap_weight * (co.gap_m + cd.gap_m) + co.extra_cost + cd.extra_cost
                            + el.cost_between(policy, co.along, cd.along))
                    start_links.append((T, cost, Step(el, co.along, cd.along), co, cd))

        # Stop at once when no origin can reach any destination: only a direct link on one element would.
        comp = g.component_all if relaxed else g.component_eligible
        if not any(link[0] == T for link in start_links):
            reach = {comp[link[0]] for link in start_links}
            if not any(comp[node] in reach for node in out_links):
                raise self._no_route(origins, destinations)

        adjacency = (g.links, g.links_excluded) if relaxed else (g.links,)
        best = {S: 0.0}
        prev: dict[int, tuple] = {}
        heap = [(0.0, 0, S)]
        counter, settled = 1, 0
        done = set()
        while heap:
            cost, _, node = heapq.heappop(heap)
            if node in done:
                continue
            done.add(node)
            if node == T:
                break
            settled += 1
            if settled % 512 == 1:
                if cancel is not None and cancel.is_set():
                    raise Cancelled()
                if time.monotonic() - start > self.timeout_s or settled > self.max_settled:
                    raise RouteError(504, 'route_timeout', 'The route search took too long.', {'timeout_s': self.timeout_s})
            if node == S:
                links = [(link[0], link[1], ('start',) + tuple(link[2:])) for link in start_links]
            else:
                for adj in adjacency:
                    for nxt, w, idx, forward in adj.get(node, ()):
                        nc = cost + w
                        if nc < best.get(nxt, math.inf) - 1e-9:
                            best[nxt] = nc
                            prev[nxt] = (node, ('edge', idx, forward))
                            heapq.heappush(heap, (nc, counter, nxt))
                            counter += 1
                ends = out_links.get(node)
                if not ends:
                    continue
                links = [(target, w, ('end', step, c)) for target, w, step, c in ends]
            for nxt, w, how in links:
                nc = cost + w
                if nc < best.get(nxt, math.inf) - 1e-9:
                    best[nxt] = nc
                    prev[nxt] = (node, how)
                    heapq.heappush(heap, (nc, counter, nxt))
                    counter += 1
        if T not in done:
            raise self._no_route(origins, destinations)

        # Walk back.
        chain = []
        node = T
        while node != S:
            parent, how = prev[node]
            chain.append(how)
            node = parent
        chain.reverse()
        steps, origin_c, dest_c = [], None, None
        for how in chain:
            if how[0] == 'start':
                if len(how) == 4:              # S -> T on one element
                    steps.append(how[1])
                    origin_c, dest_c = how[2], how[3]
                else:
                    origin_c = how[2]
                    if how[1] is not None:
                        steps.append(how[1])
            elif how[0] == 'edge':
                steps.append(self._step(g.elements[how[1]], how[2]))
            else:
                dest_c = how[2]
                if how[1] is not None:
                    steps.append(how[1])
        return self._response(steps, origin_c, dest_c)

    @staticmethod
    def _step(el: Element, forward: bool) -> Step:
        if el.kind in ('footpath_side', 'mapped_path'):
            return Step(el, 0.0, el.length_m) if forward else Step(el, el.length_m, 0.0)
        if el.kind == 'footpath_part':
            return Step(el.parent, el.pa, el.pb) if forward else Step(el.parent, el.pb, el.pa)
        return Step(el, 0.0, el.length_m or 0.0, reverse=not forward)

    def _no_route(self, origins, destinations) -> RouteError:
        def nodes(cs):
            out = set()
            for c in cs:
                out.update([c.corner] if c.element is None else [c.element.u, c.element.v])
            return out
        o, d = nodes(origins), nodes(destinations)
        main = self.g.main_component
        details = {'origin_in_main_network': any(self.g.component_eligible[x] == main for x in o),
                   'destination_in_main_network': any(self.g.component_eligible[x] == main for x in d)}
        comp = self.g.component_all
        joined = {comp[x] for x in o} & {comp[x] for x in d}
        if joined:
            return RouteError(404, 'no_route', 'No route avoids the excluded footpath.', {'reason': 'blocked_by_exclusions', **details})
        return RouteError(404, 'no_route', 'The origin and destination are not connected in the graph.', {'reason': 'disconnected', **details})

    # -------------------------------------------------------------- response

    def _response(self, steps: list[Step], oc: Candidate, dc: Candidate) -> dict:
        g, policy = self.g, self.policy
        lnglat = lambda p: g.proj.lnglat(*p)
        legs, warnings, route_coords = [], [], []
        evidence = dict.fromkeys(('observed_m', 'uncertain_m', 'unknown_m'), 0.0)
        designation = dict.fromkeys(('ordinary_m', 'designated_pedestrian_m', 'designated_shared_m', 'ambiguous_m'), 0.0)
        ages = dict.fromkeys(('within_3y_m', 'older_than_3y_m', 'undated_m', 'no_observation_m'), 0.0)
        slopes = {k: {axis: dict.fromkeys(SLOPE_CATEGORIES, 0) for axis in axes} for k, axes in SLOPE_SCHEMA.items()}
        seen_obs, flagged, no_slope = set(), 0, 0
        months = []
        street_m = connector_m = mapped_m = known_m = 0.0
        crossings = shared = connectors = 0
        grade_total = _grade_acc()
        used = {'relaxed': False, 'mapped': False}
        warned = set()

        def warn(code, severity, leg, at, observed_on, message, key=None):
            k = key or (code, leg, tuple(at) if at else None)
            if k in warned:
                return
            warned.add(k)
            warnings.append({'code': code, 'severity': severity, 'leg': leg, 'at': at,
                             'observed_on': observed_on.strftime('%Y-%m') if observed_on else None, 'message': message})

        def add_gap(c: Candidate):
            legs.append({'index': len(legs), 'kind': 'endpoint_gap', 'which': c.which, 'length_m': _r(c.gap_m),
                         'evidence': 'not_assessed', 'matching': 'extended' if c.extended else 'nearest_side',
                         'crossed_streets': list(c.crossed_streets),
                         'geometry': {'type': 'LineString', 'coordinates': [lnglat(c.requested), lnglat(c.matched)]}})
            if c.extended:
                crossing = (f', crossing {" and ".join(c.crossed_streets)},' if c.crossed_streets else '')
                warn('endpoint_extended_match', 'prominent', legs[-1]['index'], lnglat(c.requested), None,
                     f'No usable footpath was found right beside the {c.which}, so the route starts from the nearest '
                     f'one, {c.gap_m:.0f} m away{crossing} on {c.street_name or "an unnamed street"}. '
                     f'The way there is not assessed.')
            else:
                warn('endpoint_gap_not_assessed', 'info', legs[-1]['index'], lnglat(c.requested), None,
                     f'The {c.gap_m:.0f} m between the {c.which} and the footpath is not assessed.')
            if c.side_ambiguous:
                warn('endpoint_side_ambiguous', 'prominent', legs[-1]['index'], lnglat(c.requested), None,
                     f'The {c.which} is on the street centreline; which side of the street was assumed.')

        def raised_kerb(leg):
            m = leg.get('mapped') or {}
            if m.get('kerb') == 'raised':
                warn('mapped_raised_kerb', 'prominent', leg['index'], leg['at'], None,
                     f'OpenStreetMap maps a raised kerb at this crossing of {leg["crossed_street"] or "the street"}. '
                     'Maply has not checked it.')

        def add_mapped(current, el, a, b):
            lo, hi = sorted((a, b))
            key = ('mapped', None if el.join else tuple(el.osm_way_ids), tuple(el.excluded))
            t = el.mapped or {}
            if current is not None and current['kind'] == 'mapped_path' and (
                    el.join or current['_join_only'] or current['_key'] == key):
                if current['_join_only'] and not el.join:
                    current.update(highway=t.get('highway'), name=t.get('name'), surface=t.get('surface'),
                                   width=t.get('width'), incline=t.get('incline'), wheelchair=t.get('wheelchair'))
                    current['_join_only'], current['_key'] = False, key
            else:
                current = {'index': len(legs), 'kind': 'mapped_path', 'osm_way_ids': [], 'highway': t.get('highway'),
                           'name': t.get('name'), 'surface': t.get('surface'), 'width': t.get('width'),
                           'incline': t.get('incline'), 'wheelchair': t.get('wheelchair'), 'length_m': 0.0,
                           'evidence': 'mapped', 'known_problems': [], '_grade': _grade_acc(), '_coords': [],
                           '_key': key, '_join_only': el.join}
                legs.append(current)
            used['mapped'] = True
            length = hi - lo
            current['length_m'] += length
            current['osm_way_ids'] = sorted(set(current['osm_way_ids']) | set(el.osm_way_ids))
            current['known_problems'] = sorted(set(current['known_problems']) | set(el.excluded))
            _add_grade(current['_grade'], el, lo, hi)
            _add_grade(grade_total, el, lo, hi)
            shown = [lnglat(p) for p in substring(el.line, el.cum, a, b)]
            current['_coords'].extend(shown if not current['_coords'] else shown[1:])
            route_coords.extend(shown)
            i = current['index']
            if el.notes:
                note_warnings(warn, el, lo, hi, i)
            warn('mapped_path_unsurveyed', 'prominent', i, shown[0], None,
                 'This path comes from OpenStreetMap. Maply has no survey photos of it, so its surface, width, kerbs '
                 'and slopes are not checked.', key=('mapped_path_unsurveyed', i))
            if el.excluded:
                used['relaxed'] = True
                warn('route_uses_excluded_footpath', 'prominent', i, shown[0], None, problem_message(el.excluded),
                     key=('route_uses_excluded_footpath', i))
            if 'mapped_steps' in el.excluded:
                warn('mapped_steps', 'prominent', i, shown[0], None, 'OpenStreetMap maps steps here.', key=('mapped_steps', i))
            if not el.join and (t.get('highway') == 'corridor' or t.get('indoor') not in (None, 'no')):
                warn('mapped_indoor', 'prominent', i, shown[0], None,
                     'This part goes indoors (mapped in OpenStreetMap), for example through an arcade or station. '
                     'It may be closed outside opening hours.', key=('mapped_indoor', i))
            if not el.join and el.unit == policy.mapped_unpaved_multiplier:
                warn('mapped_surface_unpaved', 'info', i, shown[0], None,
                     'OpenStreetMap maps this path as unpaved or rough.', key=('mapped_surface_unpaved', i))
            return current, length

        add_gap(oc)
        current = None
        for st in steps:
            el = st.element
            if el.kind == 'footpath_side':
                lo, hi = sorted((st.a, st.b))
                if hi - lo < 0.05:
                    continue
                length = hi - lo
                key = (el.street_name, el.side, el.designation, tuple(el.excluded))
                if current is None or current['_key'] != key:
                    current = {'index': len(legs), 'kind': 'footpath_side', 'street_name': el.street_name, 'side': el.side,
                               'facing': el.facing, 'designation': el.designation, 'designation_basis': el.designation_basis,
                               'osm_way_ids': [], 'length_m': 0.0,
                               'evidence_m': dict.fromkeys(evidence, 0.0), 'imagery_age_m': dict.fromkeys(ages, 0.0),
                               'observations': 0, 'flagged_uncertain': 0, 'known_problems': list(el.excluded),
                               '_months': [], '_coords': [], '_key': key, '_grade': _grade_acc()}
                    legs.append(current)
                current['length_m'] += length
                _add_grade(current['_grade'], el, lo, hi)
                _add_grade(grade_total, el, lo, hi)
                if el.excluded:
                    used['relaxed'] = True
                    known_m += length
                    warn('route_uses_excluded_footpath', 'prominent', current['index'], None, None,
                         problem_message(el.excluded), key=('route_uses_excluded_footpath', current['index']))
                current['osm_way_ids'] = sorted(set(current['osm_way_ids']) | set(el.osm_way_ids))
                if current['designation_basis'] != el.designation_basis:
                    current['designation_basis'] = 'several'
                street_m += length
                designation[el.designation + '_m'] += length
                for iv in el.intervals:
                    overlap = min(hi, iv.b) - max(lo, iv.a)
                    if overlap > 0:
                        current['evidence_m'][iv.evidence + '_m'] += overlap
                        evidence[iv.evidence + '_m'] += overlap
                        age = iv.age(g.stale_before)
                        current['imagery_age_m'][age + '_m'] += overlap
                        ages[age + '_m'] += overlap
                for ro in el.observations:
                    if lo - 1e-6 <= ro.along <= hi + 1e-6 and ro.row.id not in seen_obs:
                        seen_obs.add(ro.row.id)
                        current['observations'] += 1
                        if ro.facts.flagged:
                            current['flagged_uncertain'] += 1
                            flagged += 1
                        if ro.row.observed_on:
                            current['_months'].append(ro.row.observed_on)
                            months.append(ro.row.observed_on)
                        if ro.facts.has_slope:
                            for kind, axes in ro.facts.slopes.items():
                                for axis, cats in axes.items():
                                    for cat, n in cats.items():
                                        slopes[kind][axis][cat] += n
                        else:
                            no_slope += 1
                if el.notes:
                    note_warnings(warn, el, lo, hi, current['index'])
                for ro, finding in el.findings:
                    if lo - 1e-6 <= ro.along <= hi + 1e-6:
                        warn(finding.code, finding.severity, current['index'], [round(ro.row.lng, 7), round(ro.row.lat, 7)],
                             ro.row.observed_on, finding.message, key=(finding.code, ro.row.id))
                part = substring(el.line, el.cum, st.a / el.scale, st.b / el.scale)
                # The offset is relative to the traversal direction; flip it when walking against the line.
                sign = (1 if el.side == 'left' else -1) * (1 if st.a <= st.b else -1)
                shown = [lnglat(p) for p in offset(part, sign * policy.display_offset_m)]
                current['_coords'].extend(shown if not current['_coords'] else shown[1:])
                route_coords.extend(shown)
            elif el.kind in ('crossing', 'shared_surface_transition'):
                current = None
                at = lnglat(g.node_xy[el.node_id])
                legs.append({'index': len(legs), 'kind': el.kind, 'crossed_street': el.street_name, 'at': at,
                             'length_m': None, 'evidence': 'unverified', 'nearby_observations': dict(el.nearby),
                             'mapped': el.mapped, 'geometry': {'type': 'Point', 'coordinates': at}})
                if el.kind == 'crossing':
                    crossings += 1
                    warn('crossing_unverified', 'prominent', legs[-1]['index'], at, None, crossing_message(el.street_name, el.mapped))
                else:
                    shared += 1
                    warn('shared_surface_transition_unverified', 'prominent', legs[-1]['index'], at, None,
                         f'Moving across {el.street_name or "a designated street"}: the surface and kerbs here are not known.')
                raised_kerb(legs[-1])
                if el.excluded:
                    used['relaxed'] = True
                    warn('route_uses_excluded_footpath', 'prominent', legs[-1]['index'], at, None, problem_message(el.excluded))
            elif el.kind == 'mapped_path':
                forward = st.a <= st.b
                lo, hi = sorted((st.a, st.b))
                cuts = sorted((x for x in el.path_crossings if lo - 1e-9 <= x[0] <= hi + 1e-9),
                              key=lambda x: x[0], reverse=not forward)
                pos = st.a
                for cut in cuts + [None]:
                    end = st.b if cut is None else cut[0]
                    current, length = add_mapped(current, el, pos, end)
                    mapped_m += length
                    if el.excluded:
                        known_m += length
                    if cut is not None:
                        current = None
                        crossings += 1
                        at = lnglat(cut[2])
                        legs.append({'index': len(legs), 'kind': 'crossing', 'crossed_street': cut[1], 'at': at,
                                     'length_m': None, 'evidence': 'unverified',
                                     'nearby_observations': dict.fromkeys(KERB_KEYS, 0), 'mapped': cut[3],
                                     'geometry': {'type': 'Point', 'coordinates': at}})
                        warn('crossing_unverified', 'prominent', legs[-1]['index'], at, None, crossing_message(cut[1], cut[3]))
                        raised_kerb(legs[-1])
                        pos = cut[0]
            else:  # connector
                current = None
                coords = el.line if not st.reverse else el.line[::-1]
                shown = [lnglat(p) for p in coords]
                connectors += 1
                connector_m += el.length_m
                legs.append({'index': len(legs), 'kind': 'connector', 'length_m': _r(el.length_m), 'evidence': 'inferred',
                             'geometry': {'type': 'LineString', 'coordinates': shown}})
                warn('connector_inferred', 'prominent', legs[-1]['index'], shown[0], None,
                     'This link was inferred where mapped streets stop short of each other; it was never observed.')
                route_coords.extend(shown)
        add_gap(dc)

        model = ('the NSW 5 m elevation model' if g.elevation_source == grade_model.SOURCE
                 else 'a local elevation model')
        for leg in legs:
            if leg['kind'] not in ('footpath_side', 'mapped_path'):
                continue
            acc = leg.pop('_grade')
            leg['grade'] = _grade_out(acc) if g.elevation_available else None
            if leg['grade']:
                start_at = leg['_coords'][0] if leg['_coords'] else None
                what = 'path' if leg['kind'] == 'mapped_path' else 'footpath'
                if acc['steep_m'] >= 5:
                    warn('steep_grade_mapped', 'prominent', leg['index'], start_at, None,
                         f'About {acc["steep_m"]:.0f} m of this {what} is steeper than 1:12 (8.3 %) on {model}, '
                         f'up to about {acc["max_pct"]:.0f} %. Approximate, not measured on site.')
                elif acc['moderate_m'] >= 10:
                    warn('moderate_grade_mapped', 'info', leg['index'], start_at, None,
                         f'About {acc["moderate_m"]:.0f} m of this {what} has a moderate grade (5 to 8.3 %) on '
                         f'{model}. Approximate.')
            if leg['kind'] == 'mapped_path':
                leg['geometry'] = {'type': 'LineString', 'coordinates': leg.pop('_coords')}
                leg.pop('_key'), leg.pop('_join_only')
                leg['length_m'] = _r(leg['length_m'])
                continue
            ms = leg.pop('_months')
            leg['imagery_months'] = {'from': min(ms).strftime('%Y-%m'), 'to': max(ms).strftime('%Y-%m')} if ms else None
            leg['geometry'] = {'type': 'LineString', 'coordinates': leg.pop('_coords')}
            leg.pop('_key')
            leg['length_m'] = _r(leg['length_m'])
            leg['evidence_m'] = {k: _r(v) for k, v in leg['evidence_m'].items()}
            leg['imagery_age_m'] = {k: _r(v) for k, v in leg['imagery_age_m'].items()}
            if leg['evidence_m']['unknown_m'] > 0:
                warn('footpath_unknown', 'prominent', leg['index'], leg['geometry']['coordinates'][0], None,
                     f'{leg["evidence_m"]["unknown_m"]:.0f} m of this footpath has no observation.')

        severity_order = {'prominent': 0, 'info': 1}
        warnings.sort(key=lambda w: (w['leg'], severity_order[w['severity']]))
        truncated = len(warnings) > MAX_WARNINGS
        dedup_coords = []
        for c in route_coords:
            if not dedup_coords or dedup_coords[-1] != c:
                dedup_coords.append(c)
        limits = ['preview_only', 'crossings_inferred_at_junctions', 'camera_position_not_feature_position',
                  'width_not_measured', 'slope_categorical_only', 'imagery_age', 'endpoint_gap_not_assessed']
        if connectors:
            limits.append('connectors_inferred')
        if oc.extended or dc.extended:
            limits.append('endpoint_extended_match')
        if not g.designator.available:
            limits.append('designation_unavailable')
        mapped_end = any(c.element is not None and c.element.kind == 'mapped_path' for c in (oc, dc))
        if used['mapped'] or mapped_end:
            limits.append('osm_paths_mapped_not_surveyed')
        if g.elevation_available:
            limits.append('grade_from_elevation_model')
        if g.authority_available:
            limits.append('government_registers')
        if used['relaxed']:
            limits.append('through_known_problems')
        tier = ('through_known_problems' if used['relaxed'] else 'mapped_paths' if used['mapped'] or mapped_end
                else 'surveyed_extended' if oc.extended or dc.extended else 'surveyed')
        s = g.snapshot
        return {
            'api_version': API_VERSION,
            'status': 'unverified_preview',
            'navigation_allowed': False,
            'plan_tier': tier,
            'release': s.release.public(),
            'graph_version': g.version,
            'policy_version': policy.version,
            'as_of_date': g.as_of.isoformat(),
            'endpoints': {c.which: {'requested': lnglat(c.requested), 'matched': lnglat(c.matched), 'gap_m': _r(c.gap_m),
                                    'street_name': c.street_name, 'side': c.side, 'facing': c.facing,
                                    'side_ambiguous': c.side_ambiguous,
                                    'matching': 'extended' if c.extended else 'nearest_side',
                                    'crossed_streets': list(c.crossed_streets)} for c in (oc, dc)},
            'summary': {
                'route_m': _r(street_m + connector_m + mapped_m), 'street_m': _r(street_m), 'connector_m': _r(connector_m),
                'mapped_path_m': _r(mapped_m), 'known_problem_m': _r(known_m),
                'grade_m': {k: _r(grade_total[k]) for k in GRADE_KEYS} if g.elevation_available else None,
                'grade_source': {'name': g.elevation_source, 'approximate': True} if g.elevation_available else None,
                'endpoint_gap_m': _r(oc.gap_m + dc.gap_m),
                'evidence_m': {k: _r(v) for k, v in evidence.items()},
                'designation_m': {k: _r(v) for k, v in designation.items()},
                'imagery_age_m': {k: _r(v) for k, v in ages.items()},
                'imagery_months': {'from': min(months).strftime('%Y-%m'), 'to': max(months).strftime('%Y-%m')} if months else None,
                'crossings': {'count': crossings, 'shared_surface_transitions': shared},
                'connectors': {'count': connectors},
                'observations': {'count': len(seen_obs), 'flagged_uncertain': flagged},
            },
            'slope_observations': {'unit': 'feature_observations', **slopes, 'observations_without_slope': no_slope},
            'width': {'status': 'not_measured'},
            'warnings': warnings[:MAX_WARNINGS],
            'warnings_truncated': truncated,
            'legs': legs,
            'geometry': {'type': 'LineString', 'coordinates': dedup_coords},
            'display_offset_m': policy.display_offset_m,
            'limits': limits,
        }


def coverage(graph: Graph) -> dict:
    s = graph.snapshot
    obs = s.observations
    dated = sorted(o.observed_on for o in obs if o.observed_on)
    lngs = [c[0] for _, g in s.coverage for poly in g['coordinates'] for ring in poly for c in ring]
    lats = [c[1] for _, g in s.coverage for poly in g['coordinates'] for ring in poly for c in ring]
    if len(s.coverage) == 1:
        geometry = s.coverage[0][1]
    else:
        geometry = {'type': 'MultiPolygon', 'coordinates': [p for _, g in s.coverage for p in g['coordinates']]}
    skip = {'through_known_problems'}                      # route-specific, never a standing limit
    if graph.designator.available:
        skip.add('designation_unavailable')
    skip.add('no_footway_network' if graph.osm_available else 'osm_paths_mapped_not_surveyed')
    if not graph.elevation_available:
        skip.add('grade_from_elevation_model')
    if not graph.authority_available:
        skip.add('government_registers')
    limits = [k for k in LIMITS if k not in skip]
    if any(o.source == 'community' for o in obs):
        limits.remove('no_community_observations')
    return {
        'api_version': API_VERSION,
        'release': s.release.public(),
        'snapshot': {'graph_version': graph.version, 'content_sha256': s.content_hash[:12],
                     'designations_sha256': graph.designator.digest[:12],
                     'loaded_at': s.loaded_at.isoformat().replace('+00:00', 'Z'),
                     'as_of_date': graph.as_of.isoformat(),
                     'community_observations': sum(o.source == 'community' for o in obs)},
        'area': {'name': ' + '.join(n for n, _ in s.coverage), 'approximate': True, 'enforcement': 'strict',
                 'bbox': [round(min(lngs), 6), round(min(lats), 6), round(max(lngs), 6), round(max(lats), 6)],
                 'geometry': geometry},
        'survey': {'imagery_from': dated[0].strftime('%Y-%m') if dated else None,
                   'imagery_to': dated[-1].strftime('%Y-%m') if dated else None,
                   'imagery_median': dated[len(dated) // 2].strftime('%Y-%m') if dated else None,
                   'observations': len(obs),
                   'undated_observations': sum(o.observed_on is None for o in obs),
                   'older_than_3y_observations': sum(1 for d in dated if d < graph.stale_before),
                   'flagged_uncertain_observations': sum(o.needs_verification for o in obs)},
        'graph': graph.stats,
        'policy': graph.policy.describe(),
        'limits': [{'code': k, 'message': LIMITS[k]} for k in limits],
        'snap_max_m': graph.policy.snap_max_m,
        'navigation_allowed': False,
    }
