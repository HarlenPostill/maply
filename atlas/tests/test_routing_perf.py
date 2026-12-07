"""Start-up and search speed-ups must never change an answer."""
from __future__ import annotations

import heapq
import json
import os

import pytest
from fastapi.testclient import TestClient

from atlas.routing import artifact, prebuilt
from atlas.routing.api import create_app
from atlas.routing.graph import Graph
from atlas.routing.policy import Policy
from atlas.routing.router import Router, RouteError
from atlas.routing.service import file_service
from routing_town import AS_OF, Town, designations, lnglat


def files(tmp_path, town: Town | None = None):
    snap, des = tmp_path / 'route_snapshot.json.gz', tmp_path / 'designations.json'
    artifact.write((town or Town()).snapshot(), snap)
    des.write_text(json.dumps(designations()))
    return snap, des


def started(snap, des, baked=None):
    svc = file_service(snap, des, prebuilt_path=baked)
    svc.today = lambda: AS_OF
    svc.refresh()
    return svc


def test_prebuilt_graph_is_used_only_for_the_same_inputs(tmp_path, monkeypatch):
    snap, des = files(tmp_path)
    baked = tmp_path / 'route_graph.pickle.gz'
    prebuilt.bake(snap, des, None, None, baked)
    built = started(snap, des)

    builds = []
    original = Graph.__init__
    monkeypatch.setattr(Graph, '__init__', lambda self, *a, **k: (builds.append(1), original(self, *a, **k))[1])
    fast = started(snap, des, baked)
    assert builds == []                                    # loaded, not built
    assert fast.state.graph.version == built.state.graph.version
    a, b = lnglat(50, 6), lnglat(250, 6)
    assert fast.state.router.route(a, b) == built.state.router.route(a, b)
    assert fast.check() == 'unchanged'

    # A changed designations file means the baked graph was built from other inputs: build instead.
    doc = designations()
    doc['ways'] = doc['ways'][1:]
    des.write_text(json.dumps(doc))
    assert started(snap, des, baked) and builds == [1]

    # So does a rewritten routing artifact, even with identical content.
    des.write_text(json.dumps(designations()))
    st = snap.stat()
    os.utime(snap, ns=(st.st_atime_ns, st.st_mtime_ns + 1_000_000))
    started(snap, des, baked)
    assert builds == [1, 1]


def test_damaged_prebuilt_graph_falls_back_to_a_build(tmp_path):
    snap, des = files(tmp_path)
    baked = tmp_path / 'route_graph.pickle.gz'
    baked.write_bytes(b'not a pickle')
    svc = started(snap, des, baked)
    assert svc.state.graph is not None and svc.state.error is None


def test_disconnected_endpoints_fail_without_searching(monkeypatch):
    r = Router(Graph(Town().snapshot(), Policy(reach_max_m=0, relaxed_fallback=False), designations(), AS_OF))
    pops = []
    real = heapq.heappop
    monkeypatch.setattr(heapq, 'heappop', lambda h: (pops.append(1), real(h))[1])
    with pytest.raises(RouteError) as info:
        r.route(lnglat(50, 306), lnglat(50, 6))
    assert info.value.code == 'no_route' and info.value.details['reason'] == 'disconnected'
    assert pops == []


def test_route_previews_are_gzipped_when_asked():
    from atlas.routing.service import Service
    service = Service(lambda: Town().snapshot(), designations(), today=lambda: AS_OF)
    service.refresh()
    client = TestClient(create_app(service))
    body = {'origin': dict(zip(('lng', 'lat'), lnglat(50, 6))), 'destination': dict(zip(('lng', 'lat'), lnglat(250, 6)))}
    r = client.post('/v1/route-preview', json=body, headers={'accept-encoding': 'gzip'})
    assert r.status_code == 200 and r.headers['content-encoding'] == 'gzip' and r.json()['legs']
    assert r.headers['cache-control'] == 'no-store'
    plain = client.post('/v1/route-preview', json=body, headers={'accept-encoding': 'identity'})
    assert 'content-encoding' not in plain.headers and plain.json() == r.json()
