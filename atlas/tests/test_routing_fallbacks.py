"""Plan tiers, the relaxed fallback, OSM mapped paths and crossings, elevation grades and the routing artifact."""
from __future__ import annotations

import gzip
import json

import pytest
from fastapi.testclient import TestClient

from atlas.routing import artifact, grade
from atlas.routing.api import create_app
from atlas.routing.graph import Graph
from atlas.routing.policy import Policy
from atlas.routing.router import Router, RouteError
from atlas.routing.service import Service, file_service
from atlas.routing.snapshot import SnapshotError
from routing_town import AS_OF, NODES, Town, designations, lnglat

ABSENT = 'absent'


def router(town=None, policy=Policy(), osm=None, elevation=None, doc='default') -> Router:
    town = town or Town()
    g = Graph(town.snapshot(), policy, designations() if doc == 'default' else doc, AS_OF, osm, elevation)
    return Router(g)


def go(r, a, b):
    return r.route(lnglat(*a), lnglat(*b))


def codes(route):
    return {w['code'] for w in route['warnings']}


def osm_doc(ways=(), nodes=()):
    return {'format': 'maply-osm-pedestrian/1', 'attribution': 'test (OpenStreetMap)', 'ways': list(ways), 'nodes': list(nodes)}


def way(way_id, points, node_ids, **tags):
    return {'way_id': way_id, 'tags': {'highway': 'footway', **tags}, 'nodes': list(node_ids),
            'coords': [list(lnglat(*p)) for p in points]}


def node(node_id, xy, **tags):
    lng, lat = lnglat(*xy)
    return {'node_id': node_id, 'lng': lng, 'lat': lat, 'tags': tags}


# --- plan tiers -------------------------------------------------------------------------------

def test_plan_tier_is_surveyed_or_extended():
    assert go(router(), (130, 6), (170, 6))['plan_tier'] == 'surveyed'
    assert go(router(), (130, 50), (170, 6))['plan_tier'] == 'surveyed_extended'


def test_no_route_errors_carry_the_straight_line():
    with pytest.raises(RouteError) as info:
        go(router(), (130, 6), (500, 0))
    assert info.value.details['straight_line_m'] == pytest.approx(370, abs=1)


# --- through known problems -------------------------------------------------------------------

def mall_without_footpath():
    town = Town()
    for side in ('left', 'right'):
        for along in (5, 15, 25, 35, 45, 55, 65, 75, 85, 95):
            town.observe('mall', side, along, footpath=ABSENT)
    return town


def test_relaxed_fallback_goes_through_excluded_footpath_and_marks_it():
    no_designation = {**designations(), 'ways': [w for w in designations()['ways'] if w['name'] != 'Mall']}
    strict = Policy(reach_max_m=0)
    route = go(router(mall_without_footpath(), strict, doc=no_designation), (206, 150), (206, 190))
    assert route['plan_tier'] == 'through_known_problems'
    legs = [leg for leg in route['legs'] if leg['kind'] == 'footpath_side']
    assert legs and all(leg['known_problems'] == ['footpath_absent'] for leg in legs)
    assert route['summary']['known_problem_m'] == pytest.approx(40, abs=0.5)
    w = next(w for w in route['warnings'] if w['code'] == 'route_uses_excluded_footpath')
    assert w['severity'] == 'prominent' and 'no footpath' in w['message']
    assert 'through_known_problems' in route['limits']
    with pytest.raises(RouteError):
        go(router(mall_without_footpath(), Policy(reach_max_m=0, relaxed_fallback=False), doc=no_designation),
           (206, 150), (206, 190))


def test_relaxed_fallback_is_never_used_while_another_route_exists():
    town = Town().observe('main2', 'left', 55, footpath=ABSENT)
    route = go(router(town), (50, 6), (250, 6))
    assert route['plan_tier'] == 'surveyed'
    assert route['summary']['known_problem_m'] == 0
    assert all(not leg.get('known_problems') for leg in route['legs'] if leg['kind'] == 'footpath_side')


# --- OpenStreetMap paths ----------------------------------------------------------------------

def island_path():
    # From just south of Island Lane (its right side) to beyond the dead end of the Mall at P.
    return osm_doc([way(9001, [(50, 295), (120, 250), (194, 203)], [1, 2, 3], surface='asphalt')])


def test_mapped_path_joins_an_island_to_the_network():
    with pytest.raises(RouteError) as info:
        go(router(policy=Policy(reach_max_m=0, relaxed_fallback=False)), (50, 306), (206, 150))
    assert info.value.code == 'no_route'
    route = go(router(osm=island_path()), (50, 306), (206, 150))
    assert route['plan_tier'] == 'mapped_paths'
    mapped = [leg for leg in route['legs'] if leg['kind'] == 'mapped_path']
    assert mapped and mapped[0]['osm_way_ids'] == [9001] and mapped[0]['evidence'] == 'mapped'
    assert mapped[0]['surface'] == 'asphalt'
    assert route['summary']['mapped_path_m'] > 100
    assert route['summary']['route_m'] == pytest.approx(
        route['summary']['street_m'] + route['summary']['connector_m'] + route['summary']['mapped_path_m'], abs=0.2)
    assert 'mapped_path_unsurveyed' in codes(route)
    assert 'osm_paths_mapped_not_surveyed' in route['limits']


def test_a_point_on_a_mapped_path_matches_it():
    route = go(router(osm=island_path()), (120, 250), (206, 150))
    assert route['endpoints']['origin']['gap_m'] < 1
    assert route['plan_tier'] == 'mapped_paths'


def test_mapped_steps_are_excluded_except_in_the_relaxed_fallback():
    steps = osm_doc([way(9002, [(50, 295), (120, 250), (194, 203)], [1, 2, 3], highway='steps')])
    with pytest.raises(RouteError):
        go(router(policy=Policy(reach_max_m=0, relaxed_fallback=False), osm=steps), (50, 306), (206, 150))
    route = go(router(policy=Policy(reach_max_m=0), osm=steps), (50, 306), (206, 150))
    assert route['plan_tier'] == 'through_known_problems'
    assert {'mapped_steps', 'route_uses_excluded_footpath'} <= codes(route)


def test_mapped_crossing_way_is_a_mid_block_crossing_with_its_tags():
    plain = go(router(), (150, -6), (150, 6))
    assert plain['summary']['route_m'] > 90            # round by a junction
    crossing = osm_doc([way(9003, [(150, -8), (150, 0), (150, 8)], [11, 12, 13], footway='crossing',
                            crossing='traffic_signals')],
                       [node(11, (150, -8), barrier='kerb', kerb='lowered'), node(13, (150, 8), barrier='kerb', kerb='lowered'),
                        node(12, (150, 0), highway='crossing', crossing='traffic_signals')])
    route = go(router(osm=crossing), (150, -6), (150, 6))
    assert route['summary']['route_m'] < 30
    legs = [leg for leg in route['legs'] if leg['kind'] == 'crossing']
    assert len(legs) == 1 and legs[0]['crossed_street'] == 'Main Street' and legs[0]['evidence'] == 'unverified'
    assert legs[0]['mapped']['crossing'] == 'traffic_signals' and legs[0]['mapped']['kerb'] == 'lowered'
    assert legs[0]['mapped']['signals'] is True and legs[0]['mapped']['osm_node_id'] == 12
    w = next(w for w in route['warnings'] if w['code'] == 'crossing_unverified')
    assert 'OpenStreetMap' in w['message'] and 'Not checked by Maply' in w['message']


def test_junction_crossing_takes_mapped_kerbs_and_raised_kerbs_warn():
    def crossed(route):
        return [leg['crossed_street'] for leg in route['legs'] if leg['kind'] == 'crossing']
    assert crossed(go(router(), (150, 6), (206, 50))) == ['Side Street']
    # A raised kerb mapped on the Side Street crossing: going round by two other crossings is cheaper.
    raised = osm_doc(nodes=[node(21, (200, 8), highway='crossing', crossing='marked', kerb='raised')])
    route = go(router(osm=raised), (150, 6), (206, 50))
    assert crossed(route) == ['Main Street', 'Main Street']
    # Raised kerbs on every arm: the direct crossing is used again, with its mapped facts and a warning.
    every = osm_doc(nodes=[node(21, (200, 8), highway='crossing', crossing='marked', kerb='raised'),
                           node(22, (192, 0), highway='crossing', crossing='marked', kerb='raised'),
                           node(23, (208, 0), highway='crossing', crossing='marked', kerb='raised')])
    route = go(router(osm=every), (150, 6), (206, 50))
    legs = [leg for leg in route['legs'] if leg['kind'] == 'crossing']
    assert [leg['crossed_street'] for leg in legs] == ['Side Street'] and legs[0]['mapped']['kerb'] == 'raised'
    assert 'mapped_raised_kerb' in codes(route)
    lowered = osm_doc(nodes=[node(21, (200, 8), highway='crossing', crossing='traffic_signals', kerb='lowered')])
    g = router(osm=lowered).g
    side = next(el for el in g.elements if el.kind == 'crossing' and el.mapped)
    assert side.cost_flat == Policy().mapped_accessible_crossing_penalty_m


def test_osm_sidewalk_contradicts_a_survey_absence():
    town = Town().observe('main2', 'left', 55, footpath=ABSENT)
    with pytest.raises(RouteError):
        go(router(town, Policy(reach_max_m=0, relaxed_fallback=False)), (130, 6), (170, 6))
    sidewalk = osm_doc([way(9004, [(100, 7), (200, 7)], [31, 32], footway='sidewalk')])
    r = router(town, Policy(reach_max_m=0, relaxed_fallback=False), osm=sidewalk)
    route = go(r, (130, 6), (170, 6))
    assert route['plan_tier'] == 'surveyed'
    assert ('footpath_absent_contradicted' in codes(route))
    assert route['summary']['evidence_m']['uncertain_m'] > 0
    # A sidewalk on the other side does not contradict it.
    other = osm_doc([way(9005, [(100, -7), (200, -7)], [41, 42], footway='sidewalk')])
    with pytest.raises(RouteError):
        go(router(town, Policy(reach_max_m=0, relaxed_fallback=False), osm=other), (130, 6), (170, 6))


def test_osm_ways_already_in_the_atlas_are_not_duplicated():
    doc = designations()
    mall = next(w for w in doc['ways'] if w['name'] == 'Mall')
    dup = osm_doc([{'way_id': mall['way_id'], 'tags': {'highway': 'pedestrian'}, 'nodes': [1, 2], 'coords': mall['coords']}])
    g = router(osm=dup).g
    assert not any(el.kind == 'mapped_path' for el in g.elements)


# --- grades -----------------------------------------------------------------------------------

def elevation_for(town: Town, key: str, rise_m: float) -> dict:
    snap = town.snapshot()
    sid = list(__import__('routing_town').STREETS).index(key) + 1
    edge = next(e for e in snap.edges if e.segment_id == sid)
    g = Graph(snap, Policy(), designations(), AS_OF)
    piece = g.pieces[edge.id]
    total = piece['cum'][-1]
    samples = [[total * i / 10, rise_m * i / 10] for i in range(11)]
    return {'format': grade.FORMAT, 'lines': {grade.line_key(edge.coords): samples}}


def test_steep_grade_from_elevation_is_reported_and_costs_more():
    town = Town()
    steep = elevation_for(town, 'main2', 12.0)      # 12 % over 100 m
    route = go(router(town, elevation=steep), (130, 6), (170, 6))
    leg = next(leg for leg in route['legs'] if leg['kind'] == 'footpath_side')
    assert leg['grade']['steep_m'] == pytest.approx(40, abs=0.5) and leg['grade']['max_pct'] == pytest.approx(12, abs=0.2)
    assert route['summary']['grade_m']['steep_m'] == pytest.approx(40, abs=0.5)
    assert route['summary']['grade_source']['approximate'] is True
    assert 'steep_grade_mapped' in codes(route) and 'grade_from_elevation_model' in route['limits']
    flat = go(router(town), (130, 6), (170, 6))
    assert flat['summary']['grade_m'] is None and flat['legs'][1]['grade'] is None


def test_implausible_grades_are_no_data():
    town = Town()
    cliff = elevation_for(town, 'main2', 40.0)      # 40 %: a model artefact
    route = go(router(town, elevation=cliff), (130, 6), (170, 6))
    assert route['summary']['grade_m']['steep_m'] == 0
    assert route['summary']['grade_m']['no_data_m'] == pytest.approx(40, abs=0.5)


def test_grade_intervals_partition_the_line():
    ivs = grade.intervals([[0, 0], [10, 0.2], [20, 0.4], [30, 2.0], [40, 4.0], [50, 6.0]], 50, 1.0, Policy())
    assert ivs[0].a == 0 and ivs[-1].b == 50
    assert all(a.b == pytest.approx(b.a) for a, b in zip(ivs, ivs[1:]))
    assert grade.intervals(None, 30, 1.0, Policy()) == ()           # uncovered length counts as no data


# --- routing artifact -------------------------------------------------------------------------

def test_artifact_round_trips_and_refuses_tampering(tmp_path):
    snap = Town().observe('main2', 'left', 55, footpath=ABSENT).snapshot()
    path = tmp_path / 'route_snapshot.json.gz'
    artifact.write(snap, path)
    back = artifact.read(path)
    assert back.content_hash == snap.content_hash
    assert Graph(back, Policy(), designations(), AS_OF).version == Graph(snap, Policy(), designations(), AS_OF).version
    doc = json.loads(gzip.open(path).read())
    doc['observations'][0][7] = 'absent' if doc['observations'][0][7] != 'absent' else 'present'
    with gzip.open(path, 'wb') as f:
        f.write(json.dumps(doc).encode())
    with pytest.raises(SnapshotError) as info:
        artifact.read(path)
    assert info.value.reason == 'integrity_failed'
    path.write_bytes(b'not gzip')
    with pytest.raises(SnapshotError):
        artifact.read(path)


def test_a_compacted_snapshot_routes_the_same_and_cannot_be_written(tmp_path):
    town = Town().observe('main2', 'left', 55, footpath=ABSENT)
    full = go(Router(Graph(town.snapshot(), Policy(), designations(), AS_OF)), (50, 6), (250, 6))
    snap = town.snapshot().compact()
    assert all(o.features == [] and o.facts is not None for o in snap.observations)
    compact = go(Router(Graph(snap, Policy(), designations(), AS_OF)), (50, 6), (250, 6))
    assert compact == full
    with pytest.raises(ValueError):
        artifact.write(snap, tmp_path / 'x.json.gz')


def test_file_service_serves_without_a_database_and_health_reports_the_instance(tmp_path):
    path = tmp_path / 'route_snapshot.json.gz'
    artifact.write(Town().snapshot(), path)
    svc = file_service(path, None)
    svc.today = lambda: AS_OF
    svc.refresh()
    client = TestClient(create_app(svc))
    health = client.get('/v1/health').json()
    assert health['status'] == 'ready'
    inst = health['instance']
    assert inst['snapshot_source'] == 'file' and inst['startup_s'] is not None and inst['uptime_s'] >= 0
    assert inst['started_at'].endswith('Z') and inst['loaded_at']
    assert svc.check() == 'unchanged'
    artifact.write(Town().observe('main2', 'left', 55, footpath=ABSENT).snapshot(), path)
    assert svc.check() == 'reloaded'


def test_service_rebuilds_when_osm_or_elevation_change():
    docs = {'osm': None}
    svc = Service(lambda: Town().snapshot(), designations(), today=lambda: AS_OF, osm=lambda: docs['osm'])
    svc.refresh()
    before = svc.state.graph.version
    assert svc.check() == 'unchanged'
    docs['osm'] = island_path()
    assert svc.check() == 'rebuilt' and svc.state.graph.version != before
