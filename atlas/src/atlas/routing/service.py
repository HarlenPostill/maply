"""Holds the current graph, loads it in the background and swaps it atomically on change.

Three things change a response, and each is watched:
- the atlas content (database content marker): full snapshot reload;
- the designations, OSM, elevation and authority files (content digests): graph rebuilt from the current snapshot;
- the server date, which drives imagery age: graph rebuilt from the current snapshot.
Every rebuild has a new effective graph_version.
"""
from __future__ import annotations

import logging
import threading
import time
from datetime import date, datetime, timezone
from pathlib import Path
from typing import Callable

from atlas.routing import artifact, designation
from atlas.routing import authority as authority_model
from atlas.routing import grade as grade_model
from atlas.routing import osm as osm_model
from atlas.routing.graph import Graph
from atlas.routing.policy import DEFAULT_POLICY, Policy
from atlas.routing.router import Router
from atlas.routing.snapshot import Snapshot, SnapshotError, connect_readonly, load_with_retry, read_marker

log = logging.getLogger('atlas.routing')


class State:
    def __init__(self, graph: Graph | None = None, error: str = 'loading'):
        self.graph = graph
        self.router = Router(graph) if graph else None
        self.error = None if graph else error


PROCESS_STARTED = time.time()


def _source(value):
    if hasattr(value, 'current'):
        return value.current
    return value if callable(value) else (lambda: value)


def _digest(source, model) -> str:
    """An input's content digest: a file source keeps it, so its document need not stay in memory."""
    if hasattr(source, 'digest'):
        return source.digest()
    return model.content_digest(_source(source)())


class Service:
    """Snapshot provider. `load`, `designations`, `osm`, `elevation`, `today` and `marker` are injectable.

    `designations`, `osm` and `elevation` are documents, or callables returning the current one.
    `source` says where snapshots come from (`file` or `database`), for the health endpoint.
    """

    def __init__(self, load: Callable[[], Snapshot], designations: dict | None | Callable[[], dict | None] = None,
                 policy: Policy = DEFAULT_POLICY, today: Callable[[], date] = date.today,
                 marker: Callable[[], tuple] | None = None, osm=None, elevation=None, source: str = 'database',
                 started_at: float | None = None, prebuilt: Callable[[], Graph | None] | None = None,
                 authority=None):
        self._load, self._marker = load, marker
        self._authority, self._authority_input = _source(authority), authority
        self._prebuilt = prebuilt
        self._designations = _source(designations)
        self._osm, self._elevation = _source(osm), _source(elevation)
        self._osm_input, self._elevation_input = osm, elevation
        self.policy, self.today = policy, today
        self.source = source
        self.started_at = PROCESS_STARTED if started_at is None else started_at
        self.ready_after_s: float | None = None
        self.state = State()
        self._lock = threading.Lock()
        self._stop = threading.Event()

    def instance(self) -> dict:
        """When this process started, how long it took to be ready, and where its snapshot came from."""
        now = time.time()
        graph = self.state.graph
        iso = lambda t: datetime.fromtimestamp(t, timezone.utc).isoformat(timespec='seconds').replace('+00:00', 'Z')
        return {'started_at': iso(self.started_at), 'uptime_s': round(now - self.started_at, 1),
                'startup_s': None if self.ready_after_s is None else round(self.ready_after_s, 2),
                'snapshot_source': self.source,
                'loaded_at': graph.snapshot.loaded_at.isoformat().replace('+00:00', 'Z') if graph else None}

    def refresh(self) -> None:
        """Full reload of the atlas snapshot, then a graph build. The first load uses a prebuilt graph
        when one matches the current inputs exactly."""
        if self.state.graph is None and self._prebuilt is not None:
            prebuilt, self._prebuilt = self._prebuilt(), None
            if prebuilt is not None:
                if prebuilt.as_of != self.today():
                    prebuilt = prebuilt.at(self.today())
                with self._lock:
                    self.state = State(prebuilt)
                    self.ready_after_s = time.time() - self.started_at
                log.info('graph ready (prebuilt): release %s, %s', prebuilt.snapshot.release.id, prebuilt.version)
                return
        try:
            snapshot = self._load()
        except SnapshotError as exc:
            log.error('snapshot rejected: %s', exc.reason)
            with self._lock:
                if self.state.graph is None or exc.reason in ('integrity_failed', 'misconfigured'):
                    self.state = State(error=exc.reason)
            return
        self._rebuild(snapshot)

    def _rebuild(self, snapshot: Snapshot) -> None:
        snapshot.compact()
        graph = Graph(snapshot, self.policy, self._designations(), self.today(), self._osm(), self._elevation(),
                      authority_doc=self._authority())
        with self._lock:
            self.state = State(graph)
            if self.ready_after_s is None:
                self.ready_after_s = time.time() - self.started_at
        log.info('graph ready: release %s, %s', snapshot.release.id, graph.version)

    def check(self) -> str:
        """One watch cycle. Returns what was done: loaded, reloaded, rebuilt or unchanged."""
        graph = self.state.graph
        if graph is None:
            self.refresh()
            return 'loaded'
        if self._marker is not None:
            try:
                if self._marker() != graph.snapshot.marker:
                    self.refresh()
                    return 'reloaded'
            except Exception as exc:  # never log connection details
                log.warning('change check failed: %s', type(exc).__name__)
        try:
            doc = self._designations()
            osm_digest = _digest(self._osm_input, osm_model)
            elevation_digest = _digest(self._elevation_input, grade_model)
            authority_digest = _digest(self._authority_input, authority_model)
        except Exception as exc:  # a half-written or invalid file: keep serving the current graph
            log.warning('designations, OSM, elevation or authority file unreadable: %s', type(exc).__name__)
            return 'unchanged'
        if (designation.content_digest(doc) != graph.designator.digest
                or osm_digest != graph.osm_digest or elevation_digest != graph.elevation_digest
                or authority_digest != graph.authority_digest):
            self._rebuild(graph.snapshot)
            return 'rebuilt'
        if self.today() != graph.as_of:
            # Only imagery age depends on the date: the same elements on the new date, no second graph.
            dated = graph.at(self.today())
            with self._lock:
                self.state = State(dated)
            log.info('graph re-dated: %s', dated.version)
            return 'rebuilt'
        return 'unchanged'

    def run_background(self, interval_s: float) -> threading.Thread:
        def loop():
            while not self._stop.is_set():
                try:
                    self.check()
                except Exception as exc:
                    # Keep the last complete state and retry transient input/build failures.
                    log.warning('graph refresh failed: %s', type(exc).__name__)
                if self._stop.wait(interval_s):
                    break
        thread = threading.Thread(target=loop, name='atlas-snapshot', daemon=True)
        thread.start()
        return thread

    def stop(self):
        self._stop.set()


class JsonFile:
    """An optional JSON input file. The document is read when a graph is built and then let go; only its
    content digest is kept (recomputed when the file's size or mtime changes) for change checks."""

    def __init__(self, path: Path | None, loader: Callable[[Path], dict | None], model):
        self.path, self.loader, self.model = path, loader, model
        self._stamp, self._digest = None, 'none'

    def _stat(self):
        if not self.path or not self.path.is_file():
            return None
        st = self.path.stat()
        return (st.st_mtime_ns, st.st_size)

    def current(self) -> dict | None:
        stamp = self._stat()
        doc = None if stamp is None else self.loader(self.path)
        self._stamp, self._digest = stamp, self.model.content_digest(doc)
        return doc

    def digest(self) -> str:
        if self._stat() != self._stamp:
            self.current()
        return self._digest


def database_service(url: str, designations_path: Path | None, policy: Policy = DEFAULT_POLICY,
                     osm_path: Path | None = None, elevation_path: Path | None = None,
                     authority_path: Path | None = None) -> Service:
    def marker():
        with connect_readonly(url, timeout_s=10) as conn:
            return read_marker(conn)
    return Service(lambda: load_with_retry(url), designation.FileSource(designations_path).current, policy, marker=marker,
                   osm=JsonFile(osm_path, osm_model.load, osm_model),
                   elevation=JsonFile(elevation_path, grade_model.load, grade_model),
                   authority=JsonFile(authority_path, authority_model.load, authority_model))


def file_service(snapshot_path: Path, designations_path: Path | None, policy: Policy = DEFAULT_POLICY,
                 osm_path: Path | None = None, elevation_path: Path | None = None,
                 prebuilt_path: Path | None = None, authority_path: Path | None = None) -> Service:
    """Serves from a routing artifact. No database is ever contacted; a replaced file is reloaded.

    `prebuilt_path` is a graph baked from these same files (`atlas.routing.prebuilt`); it is used for
    the first load only when it matches them exactly."""
    designations = designation.FileSource(designations_path)
    osm = JsonFile(osm_path, osm_model.load, osm_model)
    elevation = JsonFile(elevation_path, grade_model.load, grade_model)
    authority = JsonFile(authority_path, authority_model.load, authority_model)

    def marker():
        return artifact.file_marker(snapshot_path)

    def prebuilt():
        from atlas.routing import prebuilt as baked
        return baked.load(prebuilt_path, snapshot_path, designations.current(), osm.current(), elevation.current(),
                          policy, authority.current())
    return Service(lambda: artifact.read(snapshot_path), designations.current, policy, marker=marker, osm=osm,
                   elevation=elevation, source='file', prebuilt=prebuilt if prebuilt_path else None, authority=authority)
