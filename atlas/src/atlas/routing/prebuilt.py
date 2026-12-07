"""A routing graph built ahead of time, so a woken service answers in about a second.

    python -m atlas.routing.prebuilt OUTPUT [--snapshot ...] [--designations ...] [--osm ...] [--elevation ...]

Building the graph from the routing artifact takes several seconds. The API image runs this
module once at build time and keeps the result next to its inputs. At start-up the service
loads it only when it was built from exactly the files it is about to serve (the artifact's
file marker and the content digests of the designations, OSM, elevation and authority inputs), with the
same policy, Python and code. Anything else is ignored and the graph is built as usual.

The file is a pickle. It is only ever read from the image's own read-only directory, written
by the image build itself, never from a request or a download.
"""
from __future__ import annotations

import argparse
import gzip
import hashlib
import logging
import os
import pickle
import sys
from dataclasses import asdict
from datetime import date
from pathlib import Path

from atlas.routing import artifact, designation
from atlas.routing import authority as authority_model
from atlas.routing import grade as grade_model
from atlas.routing import osm as osm_model
from atlas.routing.graph import Graph
from atlas.routing.policy import DEFAULT_POLICY, Policy

log = logging.getLogger('atlas.routing')
FORMAT = 'maply-route-graph/1'
RECURSION_LIMIT = 100_000      # the element and corner structures are deep for the default pickler


def code_digest() -> str:
    """Digest of the routing sources, so a graph pickled by other code is never loaded."""
    h = hashlib.sha256()
    root = Path(__file__).parent
    for p in sorted(root.glob('*.py')):
        h.update(p.name.encode() + b'\0' + p.read_bytes())
    return h.hexdigest()


def key(snapshot_path: Path, designations_doc, osm_doc, elevation_doc, policy: Policy, authority_doc=None) -> dict:
    return {'format': FORMAT, 'python': sys.version.split()[0], 'code': code_digest(),
            'snapshot_marker': list(artifact.file_marker(snapshot_path)),
            'designations': designation.content_digest(designations_doc),
            'osm': osm_model.content_digest(osm_doc), 'elevation': grade_model.content_digest(elevation_doc),
            'authority': authority_model.content_digest(authority_doc),
            'policy': asdict(policy)}


def bake(snapshot_path: Path, designations_path: Path | None, osm_path: Path | None, elevation_path: Path | None,
         output: Path, policy: Policy = DEFAULT_POLICY, authority_path: Path | None = None) -> dict:
    des = designation.load(designations_path) if designations_path and designations_path.is_file() else None
    osm = osm_model.load(osm_path) if osm_path and osm_path.is_file() else None
    ele = grade_model.load(elevation_path) if elevation_path and elevation_path.is_file() else None
    auth = authority_model.load(authority_path) if authority_path and authority_path.is_file() else None
    graph = Graph(artifact.read(snapshot_path).compact(), policy, des, date.today(), osm, ele, authority_doc=auth)
    header = key(snapshot_path, des, osm, ele, policy, auth)
    sys.setrecursionlimit(max(sys.getrecursionlimit(), RECURSION_LIMIT))
    tmp = output.with_name(output.name + '.tmp')
    output.parent.mkdir(parents=True, exist_ok=True)
    with gzip.open(tmp, 'wb', compresslevel=1) as f:
        pickle.dump(header, f, protocol=pickle.HIGHEST_PROTOCOL)
        pickle.dump(graph, f, protocol=pickle.HIGHEST_PROTOCOL)
    os.replace(tmp, output)
    return {'output': str(output), 'bytes': output.stat().st_size, 'graph_version': graph.version}


def load(path: Path | None, snapshot_path: Path, designations_doc, osm_doc, elevation_doc,
         policy: Policy = DEFAULT_POLICY, authority_doc=None) -> Graph | None:
    """The prebuilt graph, or None when it is missing or was built from anything else."""
    if path is None or not path.is_file():
        return None
    try:
        sys.setrecursionlimit(max(sys.getrecursionlimit(), RECURSION_LIMIT))
        with gzip.open(path, 'rb') as f:
            header = pickle.load(f)
            if header != key(snapshot_path, designations_doc, osm_doc, elevation_doc, policy, authority_doc):
                log.info('prebuilt graph ignored: built from other inputs')
                return None
            graph = pickle.load(f)
    except Exception as exc:  # a stale or damaged file only costs a normal build
        log.warning('prebuilt graph unreadable: %s', type(exc).__name__)
        return None
    return graph if isinstance(graph, Graph) else None


def main(argv=None) -> int:
    from atlas.routing.production import (DEFAULT_AUTHORITY, DEFAULT_DESIGNATIONS, DEFAULT_ELEVATION, DEFAULT_OSM,
                                          DEFAULT_SNAPSHOT)
    p = argparse.ArgumentParser(prog='atlas.routing.prebuilt')
    p.add_argument('output', type=Path)
    p.add_argument('--snapshot', type=Path, default=Path(DEFAULT_SNAPSHOT))
    p.add_argument('--designations', type=Path, default=Path(DEFAULT_DESIGNATIONS))
    p.add_argument('--osm', type=Path, default=Path(DEFAULT_OSM))
    p.add_argument('--elevation', type=Path, default=Path(DEFAULT_ELEVATION))
    p.add_argument('--authority', type=Path, default=Path(DEFAULT_AUTHORITY))
    args = p.parse_args(argv)
    logging.basicConfig(level=logging.INFO)
    print(bake(args.snapshot, args.designations, args.osm, args.elevation, args.output, authority_path=args.authority))
    return 0


if __name__ == '__main__':
    sys.exit(main())
