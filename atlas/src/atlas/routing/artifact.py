"""The routing artifact: one atlas snapshot in a single self-checking file.

`python -m atlas snapshot` (and every `publish`) reads the atlas read-only, exactly as the
API does, and writes `var/route_snapshot.json.gz`. The API image carries the file, so a
deployed service starts from it in seconds and never needs the database awake. The file
stores the snapshot's content hash; loading recomputes it and refuses a file that does not
match, so a truncated or edited file can never be served.
"""
from __future__ import annotations

import gzip
import json
import os
from datetime import date, datetime
from pathlib import Path

from atlas.routing.snapshot import (EdgeRow, ObservationRow, Release, SegmentRow, Snapshot, SnapshotError,
                                    compute_content_hash)

FORMAT = 'maply-route-snapshot/1'


def _date(v: str | None) -> date | None:
    return date.fromisoformat(v) if v else None


def dump(s: Snapshot) -> dict:
    r = s.release
    return {
        'format': FORMAT,
        'content_sha256': s.content_hash,
        'release': {'id': r.id, 'published_at': r.published_at.isoformat(), 'schema_version': r.schema_version,
                    'fingerprint': r.fingerprint, 'stats': r.stats},
        'loaded_at': s.loaded_at.isoformat(),
        'coverage': [[name, geom] for name, geom in s.coverage],
        'segments': [[g.id, g.street_name, g.highway, g.length_m, g.coords] for g in s.segments.values()],
        'edges': [[e.id, e.kind, e.segment_id, e.source, e.target, e.start_m, e.end_m, e.length_m, e.coords] for e in s.edges],
        'nodes': [[nid, xy[0], xy[1]] for nid, xy in s.nodes.items()],
        'observations': [[o.id, o.segment_id, o.side, o.position_m, o.lng, o.lat,
                          o.observed_on.isoformat() if o.observed_on else None, o.footpath, o.needs_verification,
                          o.source, [[k, a] for k, a in o.features]] for o in s.observations],
    }


def write(s: Snapshot, path: Path) -> dict:
    if s.compacted:
        raise ValueError('A compacted snapshot has no raw features and cannot be written.')
    body = json.dumps(dump(s), separators=(',', ':')).encode()
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + '.tmp')
    with gzip.open(tmp, 'wb', compresslevel=9) as f:
        f.write(body)
    os.replace(tmp, path)
    return {'output': str(path), 'release_id': s.release.id, 'content_sha256': s.content_hash[:12],
            'bytes': path.stat().st_size, 'observations': len(s.observations), 'edges': len(s.edges)}


def read(path: Path) -> Snapshot:
    try:
        with gzip.open(path, 'rb') as f:
            doc = json.loads(f.read())
    except (OSError, ValueError, EOFError) as exc:
        raise SnapshotError('integrity_failed', f'The routing artifact could not be read ({type(exc).__name__}).') from None
    if doc.get('format') != FORMAT:
        raise SnapshotError('integrity_failed', f'The routing artifact is not a {FORMAT} file.')
    r = doc['release']
    release = Release(r['id'], datetime.fromisoformat(r['published_at']), r['schema_version'], r['fingerprint'], r['stats'])
    segments = {row[0]: SegmentRow(*row) for row in doc['segments']}
    edges = [EdgeRow(*row) for row in doc['edges']]
    nodes = {row[0]: (row[1], row[2]) for row in doc['nodes']}
    observations = [ObservationRow(row[0], row[1], row[2], row[3], row[4], row[5], _date(row[6]), row[7], row[8], row[9],
                                   [(k, a) for k, a in row[10]]) for row in doc['observations']]
    s = Snapshot(release=release, coverage=[(n, g) for n, g in doc['coverage']], segments=segments, edges=edges,
                 nodes=nodes, observations=observations, loaded_at=datetime.fromisoformat(doc['loaded_at']),
                 marker=file_marker(path), content_hash=doc['content_sha256'])
    if compute_content_hash(s) != doc['content_sha256']:
        raise SnapshotError('integrity_failed', 'The routing artifact does not match its content hash.')
    if not s.edges or not s.coverage:
        raise SnapshotError('integrity_failed', 'The routing artifact has no graph or no coverage area.')
    for e in s.edges:
        if e.source not in nodes or e.target not in nodes or (e.kind == 'street' and e.segment_id not in segments):
            raise SnapshotError('integrity_failed', f'Routing edge {e.id} references a missing node or segment.')
    return s


def file_marker(path: Path) -> tuple:
    st = path.stat()
    return ('file', st.st_mtime_ns, st.st_size)
