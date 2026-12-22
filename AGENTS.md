# Maply

This repository has two projects:

- `tagger/`: the Maply capture, tagging and review system and its full local
  dataset (`tagger/data/`, photos and annotations). Everything below about
  running the app, data and backups refers to `tagger/`. Run its commands from
  that folder.
- `atlas/`: the database and route API for consumer products (Petal Path, wheelchair
  routing), run locally in Docker for demos. It holds facts only: no photos, confidence or evidence text. It
  is fed one way by `cd atlas && uv run python -m atlas publish`, which reads the
  tagger database read-only. See `atlas/README.md`. Atlas tests need a disposable
  database whose name contains `test`. Never point them at the real `atlas` database.

`/Users/harlenpostill/.t3/projects/maply` is the active app and source workspace.
The user has returned Maply to full local development and retired the temporary
workers and final VPS. Work locally unless explicitly asked to work on a remote
server. Nothing is deployed: the Railway atlas was taken offline on 22 December 2026
because the project is only used for local demos. Do not redeploy it unless asked.

Run the atlas from `atlas/` with `docker compose up -d`: route API on
`http://127.0.0.1:8765`, database on `127.0.0.1:5434` (volume `maply-atlas_pgdata`).
It is a separate Compose project from the tagger.

## Run the app

- From `tagger/`, `./scripts/dev.sh` builds and starts local PostGIS and the backend with Python
  reload, then runs Vite at `http://127.0.0.1:5173` with frontend hot reload.
- The local API and built app use `http://127.0.0.1:8000`. This is a Docker
  listener, never an SSH tunnel. Extension and desktop capture requests go here.
- `docker compose up -d --build` runs the built app without development reload.
- `docker compose stop` stops the local containers. Docker restarts running
  containers when its engine restarts.
- `tagger/.env` selects Compose project `maply-local-final` so it retains the
  verified database volume `maply-local-final_pgdata`. Preserve this setting.
- PostGIS binds to `127.0.0.1:5433`. The app binds to loopback only. Host backend
  settings in `backend/.env` point at this database and `tagger/data/`.
- Automatic paid tagging is disabled. Capture uses a local Chrome desktop and
  requires an explicit run and worker. No cloud supervisor is required.
- The primary UI reviews this completed job. The separate review worker only
  processes explicitly started batches. The user requested automatic acceptance
  for Review next batches: save every valid result, including unknown as unknown.
  Single-photo reviews retain manual confirmation. Record automatic acceptance
  honestly in provenance. Do not start paid review batches for implementation testing.
  Restart pauses unfinished batches; tests use stubbed provider responses.
- The local `atlas` Compose service (unrelated to the `atlas/` project) publishes
  read-only accessibility snapshots into `tagger/data/accessibility/` every 30 seconds. Both local ports serve them.

## Data and backups

The current dataset lives in `tagger/data/jobs/`. It includes 52,483
saved photos and 52,457 annotations from the completed cloud runs. The full
photo SHA256, thumbnail, and annotation check passed after the local cutover.
From `tagger/`, run `python3 scripts/verify_local_copy.py .` to verify current database references.
Its receipt is `tagger/data/local-verification.json`.

The user explicitly requested one source of truth and removal of the old backup
sets on 4 November 2026. The earlier cloud snapshots, restored workspace archive,
cutover backup, transfer bundles, deployment archives, and historical local
`maply_pgdata` volume have been removed after a fresh complete verification.
`data/backup-cleanup-receipt.json` records this cleanup. The active volume remains
`maply-local-final_pgdata`. Do not recreate partial backups or extra dataset
copies. Create a fresh backup from this active workspace only when requested.

`data/local-server.json` records the active workspace and database volume.
Never replace this dataset with old remote data. Never delete the active volume
with `docker compose down -v` or run tests against the real `maply` database.
Tests must use an isolated test database and temporary data directories.

## Retired infrastructure

The cloud tunnel and completed cloud tagging LaunchAgents are disabled and their
plists have been removed from `~/Library/LaunchAgents`. The legacy tunnel helpers
require an explicit config and reject local ports 8000 and 5173. Do not recreate
cloud forwarding or deploy to the old VPS as part of ordinary development.

`scripts/cloud/` retains historical provisioning and transfer tools. Cloud DNS,
Caddy, desktop profiles, fleet settings, and server credentials are not local
runtime dependencies. Preserve private keys and passwords in their existing
private files. Never commit data, secrets, or transfer bundles. Map tiles,
Street View, OpenStreetMap downloads, and OpenRouter inference still use their
external services; saved photos, annotations, and the database are all local.
