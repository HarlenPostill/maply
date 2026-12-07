"""docs/routing-examples/*.json are produced by the real API from the synthetic town.

UPDATE_ROUTING_EXAMPLES=1 uv run pytest tests/test_routing_examples.py  rewrites them;
otherwise the test fails when the files no longer match what the API returns.
"""
from __future__ import annotations

import json
import os
from datetime import date
from pathlib import Path

from fastapi.testclient import TestClient

from atlas.routing.api import create_app
from atlas.routing.policy import Policy
from atlas.routing.service import Service
from routing_town import AS_OF, Town, designations, ll
from test_routing_fallbacks import elevation_for, mall_without_footpath, node, osm_doc, way

EXAMPLES = Path(__file__).resolve().parents[1] / 'docs' / 'routing-examples'


def example_town() -> Town:
    town = Town()
    town.observe_every = 15.0
    steep = [('footpath_section', {'presence': 'present', 'surface': 'concrete', 'longitudinal_slope': 'steep',
                                   'cross_slope': 'apparently_level'})]
    town.observe('main2', 'left', 50, features=steep, on=date(2021, 3, 1))
    town.observe('main2', 'left', 65, on=date(2019, 6, 1))
    town.observe('side', 'right', 35, flagged=True, on=None)
    town.observe('side', 'right', 20, features=[('hazard', {'type': 'construction', 'route_relation': 'partially_encroaching',
                                                            'affected_width': 'full_width', 'bypass': 'not_visible',
                                                            'persistence': 'temporary'}),
                                                ('footpath_section', {'presence': 'present', 'surface': 'concrete'})])
    town.observe('main3', 'left', 5, features=[('kerb_ramp', {'presence': 'present', 'bottom_join': 'apparent_flush',
                                                              'slope': 'gentle', 'crossing_context': 'crossing_approach'}),
                                               ('footpath_section', {'presence': 'present', 'surface': 'concrete'})])
    return town


def too_far() -> dict:
    # The test town is too small for a point 250 m from every street, so this uses a shorter reach.
    svc = Service(lambda: example_town().snapshot(), designations(), policy=Policy(reach_max_m=30), today=lambda: AS_OF)
    svc.refresh()
    return TestClient(create_app(svc)).post('/v1/route-preview', json={'origin': ll(130, 50), 'destination': ll(206, 60)}).json()


def generated() -> dict[str, object]:
    svc = Service(lambda: example_town().snapshot(), designations(), today=lambda: AS_OF)
    svc.refresh()
    client = TestClient(create_app(svc))
    version = client.get('/v1/health').json()['graph_version']
    request = {'origin': ll(130, 20), 'destination': ll(206, 60), 'expected_graph_version': version}
    post = lambda b: client.post('/v1/route-preview', json=b).json()
    errors = {
        'outside_coverage': post({'origin': ll(130, 20), 'destination': ll(500, 0)}),
        'too_far_from_network': too_far(),
        'no_route_disconnected': post({'origin': ll(-50, 350), 'destination': ll(206, 60)}),
        'same_location': post({'origin': ll(130, 20), 'destination': ll(131, 20)}),
        'snapshot_changed': post({**request, 'expected_graph_version': 'r1-000000000000'}),
        'invalid_request': post({'origin': ll(130, 20)}),
    }
    # A path from Island Lane past the Mall's dead end, a signalised mid-block crossing of Main Street,
    # and a steep Side Street on the elevation model.
    osm = osm_doc([way(9001, [(50, 295), (120, 250), (194, 203)], [1, 2, 3], surface='asphalt'),
                   way(9003, [(150, -8), (150, 0), (150, 8)], [11, 12, 13], footway='crossing', crossing='traffic_signals')],
                  [node(11, (150, -8), barrier='kerb', kerb='lowered'), node(13, (150, 8), barrier='kerb', kerb='lowered'),
                   node(12, (150, 0), highway='crossing', crossing='traffic_signals')])
    mapped = Service(lambda: example_town().snapshot(), designations(), today=lambda: AS_OF, osm=osm,
                     elevation=elevation_for(example_town(), 'side', 10.0))
    mapped.refresh()
    mapped_client = TestClient(create_app(mapped))
    mapped_route = mapped_client.post('/v1/route-preview', json={'origin': ll(50, 306), 'destination': ll(150, -6)}).json()
    crossing_route = mapped_client.post('/v1/route-preview', json={'origin': ll(150, 6), 'destination': ll(150, -6)}).json()
    no_designation = {**designations(), 'ways': [w for w in designations()['ways'] if w['name'] != 'Mall']}
    problems = Service(lambda: mall_without_footpath().snapshot(), no_designation, policy=Policy(reach_max_m=0),
                       today=lambda: AS_OF)
    problems.refresh()
    problem_route = TestClient(create_app(problems)).post('/v1/route-preview', json={
        'origin': ll(206, 150), 'destination': ll(206, 190)}).json()
    loading = TestClient(create_app(Service(lambda: example_town().snapshot()))).get('/v1/coverage').json()
    errors['data_unavailable'] = loading
    return {'coverage.json': client.get('/v1/coverage').json(), 'route-preview-request.json': request,
            'route-preview.json': post(request), 'errors.json': errors,
            'route-preview-mapped.json': mapped_route, 'route-preview-crossing.json': crossing_route,
            'route-preview-known-problems.json': problem_route}


def test_examples_match_the_api():
    files = generated()
    if os.environ.get('UPDATE_ROUTING_EXAMPLES') == '1':
        EXAMPLES.mkdir(parents=True, exist_ok=True)
        for name, data in files.items():
            (EXAMPLES / name).write_text(json.dumps(data, indent=2, ensure_ascii=False) + '\n')
    for name, data in files.items():
        stored = json.loads((EXAMPLES / name).read_text())
        if name == 'coverage.json':          # loaded_at is the only field that changes between runs
            stored['snapshot'].pop('loaded_at', None)
            data = json.loads(json.dumps(data))
            data['snapshot'].pop('loaded_at', None)
        assert stored == json.loads(json.dumps(data)), f'{name} is out of date: UPDATE_ROUTING_EXAMPLES=1 uv run pytest {__file__}'
