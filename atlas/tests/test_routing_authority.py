"""Government asset registers and OSM lifts/indoor passages: they fill gaps, never override the survey."""
from __future__ import annotations

import io
import json
import zipfile

from atlas.routing import authority, prebuilt
from atlas.routing.graph import Graph
from atlas.routing.policy import Policy
from atlas.routing.router import Router
from atlas.routing.service import Service, file_service
from routing_town import AS_OF, Town, designations, lnglat
from test_routing_fallbacks import codes, go, node, osm_doc, way

POLICY = Policy()


def registers(signals=(), stairs=(), lifts=()) -> dict:
    return {'format': authority.FORMAT, 'sources': {k: dict(v) for k, v in authority.SOURCES.items()},
            'signals': list(signals), 'stairs': list(stairs), 'lifts': list(lifts)}


def signal(sid, xy, kind='pedestrian'):
    lng, lat = lnglat(*xy)
    return {'id': sid, 'kind': kind, 'streets': [], 'lng': lng, 'lat': lat}


def stairs(sid, xy, steps=12):
    lng, lat = lnglat(*xy)
    return {'id': sid, 'name': 'Test Stairs', 'steps': steps, 'handrails': True, 'tactile': None,
            'alternative': 'Side Street', 'lng': lng, 'lat': lat}


def lift(sid, xy):
    lng, lat = lnglat(*xy)
    return {'id': sid, 'name': 'Test Lift', 'kind': 'lift', 'door_width_m': 0.9, 'continuous_path': True,
            'lng': lng, 'lat': lat}


def graph(town=None, osm=None, auth=None) -> Graph:
    return Graph((town or Town()).snapshot(), POLICY, designations(), AS_OF, osm, None, authority_doc=auth)


def side_crossing(g):
    return next(el for el in g.elements if el.kind == 'crossing' and el.street_name == 'Side Street'
                and g.node_xy[el.node_id][1] < 50)


def crossing_legs(route):
    return [leg for leg in route['legs'] if leg['kind'] == 'crossing']


def test_pedestrian_signal_sets_the_arm_signalised_and_kerbs_decide_the_cost():
    g = graph(auth=registers([signal('P1', (201, 10))]))
    el = side_crossing(g)
    assert el.mapped['signals'] is True and el.mapped['signals_source'] == 'transport_for_nsw'
    assert el.cost_flat == POLICY.crossing_penalty_m            # kerbs unknown: no discount
    route = Router(g).route(lnglat(150, 6), lnglat(206, 50))
    leg = crossing_legs(route)[0]
    assert leg['crossed_street'] == 'Side Street' and leg['evidence'] == 'unverified'
    w = next(w for w in route['warnings'] if w['code'] == 'crossing_unverified')
    assert 'Transport for NSW lists pedestrian signals' in w['message']
    assert 'government_registers' in route['limits']
    # OSM maps lowered kerbs on an otherwise unmarked crossing: with the TfNSW signal it is an accessible crossing.
    osm = osm_doc(nodes=[node(21, (200, 8), highway='crossing', crossing='unmarked', kerb='lowered')])
    assert side_crossing(graph(osm=osm)).cost_flat == POLICY.crossing_penalty_m
    both = side_crossing(graph(osm=osm, auth=registers([signal('P1', (201, 10))])))
    assert both.cost_flat == POLICY.mapped_accessible_crossing_penalty_m and both.mapped['osm_node_id'] == 21


def test_vehicle_signal_site_is_reported_not_costed():
    g = graph(auth=registers([signal('V1', (203, 3), kind='vehicle')]))
    at_j = [el for el in g.elements if el.kind == 'crossing' and g.node_xy[el.node_id] == g.node_xy[side_crossing(g).node_id]]
    assert len(at_j) == 3
    assert all(el.mapped['intersection_signals']['equipment_id'] == 'V1' and el.mapped.get('signals') is None for el in at_j)
    assert all(el.cost_flat == POLICY.crossing_penalty_m for el in at_j)
    route = Router(g).route(lnglat(150, 6), lnglat(206, 50))
    w = next(w for w in route['warnings'] if w['code'] == 'crossing_unverified')
    assert 'traffic signals at this intersection' in w['message']
    assert g.stats['authority_sources']['vehicle_signal_sites_matched'] == 1


def test_pedestrian_signal_on_a_mapped_mid_block_crossing():
    osm = osm_doc([way(9003, [(150, -8), (150, 0), (150, 8)], [11, 12, 13], footway='crossing', crossing='unmarked')],
                  [node(11, (150, -8), barrier='kerb', kerb='lowered'), node(13, (150, 8), barrier='kerb', kerb='lowered')])
    plain = Router(graph(osm=osm)).route(lnglat(150, -6), lnglat(150, 6))
    assert crossing_legs(plain)[0]['mapped']['signals'] is False
    g = graph(osm=osm, auth=registers([signal('P2', (151, 2))]))
    route = Router(g).route(lnglat(150, -6), lnglat(150, 6))
    facts = crossing_legs(route)[0]['mapped']
    assert facts['signals'] is True and facts['tfnsw_equipment_id'] == 'P2' and facts['kerb'] == 'lowered'
    assert g.stats['authority_sources']['pedestrian_signals_on_midblock_crossings'] == 1


def test_council_stairs_warn_near_the_route_and_never_exclude():
    town = Town().observe('main2', 'left', 50, footpath='absent')
    base = graph(town)
    g = graph(town, auth=registers(stairs=[stairs('ST1', (150, 9))]))
    for a, b in zip(base.elements, g.elements):
        assert a.excluded == b.excluded                       # the survey's exclusions stand
    assert base.costs == g.costs
    route = Router(g).route(lnglat(110, -6), lnglat(190, -6))
    w = [w for w in route['warnings'] if w['code'] == 'council_stairs_nearby']
    assert len(w) == 1 and w[0]['severity'] == 'info' and '12 steps' in w[0]['message'] and 'Side Street' in w[0]['message']
    far = Router(g).route(lnglat(220, -6), lnglat(290, -6))
    assert 'council_stairs_nearby' not in codes(far)


def test_osm_lift_and_indoor_corridor_warn():
    lifted = osm_doc([way(9001, [(50, 295), (120, 250), (194, 203)], [1, 2, 3], surface='asphalt')],
                     [node(2, (120, 250), highway='elevator')])
    route = go(Router(graph(osm=lifted)), (50, 306), (206, 150))
    assert 'mapped_lift' in codes(route)
    indoor = osm_doc([way(9001, [(50, 295), (120, 250), (194, 203)], [1, 2, 3], highway='corridor', indoor='yes')])
    route = go(Router(graph(osm=indoor)), (50, 306), (206, 150))
    assert 'mapped_indoor' in codes(route) and route['plan_tier'] == 'mapped_paths'
    lift_doc = registers(lifts=[lift('LF1', (120, 255))])
    route = go(Router(graph(osm=indoor, auth=lift_doc)), (50, 306), (206, 150))
    w = next(w for w in route['warnings'] if w['code'] == 'council_lift_nearby')
    assert 'door width 0.90 m' in w['message']


def test_service_rebuilds_and_versions_follow_the_registers(tmp_path):
    docs = {'auth': None}
    svc = Service(lambda: Town().snapshot(), designations(), today=lambda: AS_OF, authority=lambda: docs['auth'])
    svc.refresh()
    before = svc.state.graph.version
    assert svc.check() == 'unchanged' and svc.state.graph.stats['authority_sources'] == {'available': False}
    docs['auth'] = registers([signal('P1', (201, 10))])
    assert svc.check() == 'rebuilt' and svc.state.graph.version != before

    # A baked graph records the registers it was built from.
    from atlas.routing import artifact
    snap, des, auth = tmp_path / 's.json.gz', tmp_path / 'd.json', tmp_path / 'a.json'
    artifact.write(Town().snapshot(), snap)
    des.write_text(json.dumps(designations()))
    auth.write_text(json.dumps(registers([signal('P1', (201, 10))])))
    baked = tmp_path / 'g.pickle.gz'
    prebuilt.bake(snap, des, None, None, baked, authority_path=auth)
    fast = file_service(snap, des, prebuilt_path=baked, authority_path=auth)
    fast.today = lambda: AS_OF
    fast.refresh()
    assert fast.state.graph.authority_available and fast.check() == 'unchanged'
    auth.write_text(json.dumps(registers()))
    assert fast.check() == 'rebuilt'


def test_register_parsers():
    rows = [{'Equipment_ID': '7', 'Asset_Type': 'Pedestrian', 'Street 1': 'GEORGE ST', 'Street 2': 'KING ST',
             'Latitude': '-33.87', 'Longitude': '151.207'},
            {'Equipment_ID': '8', 'Asset_Type': 'Vehicle', 'Latitude': '-30.0', 'Longitude': '150.0'},   # outside
            {'Equipment_ID': '9', 'Asset_Type': 'Vehicle'}]                                               # no position
    assert authority.signals_from_rows(rows, (-33.9, 151.1, -33.8, 151.3)) == [
        {'id': '7', 'kind': 'pedestrian', 'streets': ['George St', 'King St'], 'lng': 151.207, 'lat': -33.87}]
    assert [authority._width_m(v) for v in (900, '0.85', 95, None, 'n/a', 12000)] == [0.9, 0.85, 0.95, None, None, None]
    lifts = authority.lifts_from_features([
        {'geometry': {'type': 'Point', 'coordinates': [151.2, -33.8]}, 'properties': {'ID': 'ES-1', 'Name': 'Quay Escalator'}},
        {'geometry': {'type': 'Point', 'coordinates': [151.2, -33.8]}, 'properties': {'ID': 'LF-2', 'Name': 'Quay Lift',
                                                                                     'ContinuousPath': 'Yes'}}])
    assert [(x['kind'], x['continuous_path']) for x in lifts] == [('escalator', None), ('lift', True)]
    # A minimal xlsx with a shared-strings header and an inline gap.
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, 'w') as z:
        z.writestr('xl/sharedStrings.xml', '<sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
                   '<si><t>Equipment_ID</t></si><si><t>Asset_Type</t></si><si><t>Pedestrian</t></si></sst>')
        z.writestr('xl/worksheets/sheet1.xml', '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
                   '<sheetData><row><c r="A1" t="s"><v>0</v></c><c r="C1" t="s"><v>1</v></c></row>'
                   '<row><c r="A2"><v>5</v></c><c r="C2" t="s"><v>2</v></c></row></sheetData></worksheet>')
    assert authority.xlsx_rows(buf.getvalue()) == [{'Equipment_ID': '5', 'Asset_Type': 'Pedestrian'}]


def test_stairs_right_on_a_mapped_path_are_prominent():
    path = osm_doc([way(9001, [(50, 295), (120, 250), (194, 203)], [1, 2, 3], surface='asphalt')])
    near = go(Router(graph(osm=path, auth=registers(stairs=[stairs('ST2', (120, 252))]))), (50, 306), (206, 150))
    w = next(w for w in near['warnings'] if w['code'] == 'council_stairs_nearby')
    assert w['severity'] == 'prominent'
    aside = go(Router(graph(osm=path, auth=registers(stairs=[stairs('ST2', (126, 258))]))), (50, 306), (206, 150))
    assert next(w for w in aside['warnings'] if w['code'] == 'council_stairs_nearby')['severity'] == 'info'
