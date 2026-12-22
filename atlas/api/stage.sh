#!/bin/bash
# Assemble the exact upload for the `atlas-api` Railway service from an allowlist.
#
#   atlas/api/stage.sh [DIR]      # DIR must not exist; default: a new temporary directory
#
# Prints the staged directory on stdout (the manifest goes to stderr). Deploy it with
#   railway up "$DIR" --path-as-root --no-gitignore --service atlas-api --ci
#
# Only these are staged: the API Dockerfile, railway.toml, pyproject.toml, uv.lock, the Python
# sources under src/atlas, the routing artifact, the derived designations file, the optional OSM
# pedestrian, elevation and authority files, and a NOTICE. Never .env, secrets, tests, migrations, docs,
# caches, the virtualenv, or tagger data. The result is checked.
set -euo pipefail
# Provisioning creates secrets with umask 077. This stage contains only public runtime
# files; its directories must be traversable by the image's non-root user.
umask 022
atlas="$(cd "$(dirname "$0")/.." && pwd)"
dest="${1:-}"
if [ -z "$dest" ]; then
  dest="$(mktemp -d "${TMPDIR:-/tmp}/atlas-api-stage.XXXXXX")"
else
  [ -e "$dest" ] && { echo "stage: $dest already exists" >&2; exit 1; }
  mkdir -p "$dest"
fi
case "$dest" in "$atlas"|"$atlas"/*) echo "stage: stage outside the repository" >&2; exit 1;; esac

designations="$atlas/var/osm_way_designations.json"
[ -s "$designations" ] || { echo "stage: run 'uv run python -m atlas designations' first" >&2; exit 1; }
snapshot="$atlas/var/route_snapshot.json.gz"
[ -s "$snapshot" ] || { echo "stage: run 'uv run python -m atlas snapshot' (or publish) first" >&2; exit 1; }

install -m 644 "$atlas/api/Dockerfile" "$atlas/api/railway.toml" "$atlas/pyproject.toml" "$atlas/uv.lock" "$dest/"
(cd "$atlas" && find src/atlas -type f -name '*.py' -not -path '*/__pycache__/*' -print0) |
  while IFS= read -r -d '' f; do mkdir -p "$dest/$(dirname "$f")"; install -m 644 "$atlas/$f" "$dest/$f"; done
mkdir -p "$dest/var"
install -m 644 "$designations" "$dest/var/osm_way_designations.json"
install -m 644 "$snapshot" "$dest/var/route_snapshot.json.gz"
for optional in osm_pedestrian.json elevation_samples.json authority_sources.json; do
  if [ -s "$atlas/var/$optional" ]; then install -m 644 "$atlas/var/$optional" "$dest/var/$optional"; fi
done
cat > "$dest/NOTICE" <<'NOTICE'
var/osm_way_designations.json and var/osm_pedestrian.json are derived from OpenStreetMap data.
© OpenStreetMap contributors. Available under the Open Database License (ODbL) 1.0:
https://www.openstreetmap.org/copyright

var/authority_sources.json holds Transport for NSW traffic signal locations (Traffic Lights Location)
© Transport for NSW, CC BY 4.0, and City of Sydney stairs and lifts, © City of Sydney, CC BY 4.0.

var/elevation_samples.json holds heights sampled from the NSW 5 m elevation service
(NSW_5M_Elevation). © State of New South Wales (Spatial Services, Department of Customer Service).

var/route_snapshot.json.gz is one release of the Maply atlas: street facts only, no photos.
NOTICE

# Check the result: only allowlisted paths, nothing secret-looking, and a designations
# file holding only per-way street classes with its attribution.
python3 -I - "$dest" <<'PY'
import json, re, sys
from pathlib import Path
root = Path(sys.argv[1])
allowed = re.compile(r'^(Dockerfile|railway\.toml|pyproject\.toml|uv\.lock|NOTICE|var/(osm_way_designations|osm_pedestrian|elevation_samples|authority_sources)\.json|var/route_snapshot\.json\.gz|src/atlas/([a-z_]+/)*[a-z_]+\.py)$')
bad = re.compile(r'(^|/)\.|\.env|secret|passw|\.pem$|\.key$|token|credential', re.I)
files = sorted(p.relative_to(root).as_posix() for p in root.rglob('*') if p.is_file() or p.is_symlink())
problems = [f for f in files if not allowed.match(f) or bad.search(f) or (root / f).is_symlink()]
for f in files:
    # A password in a connection string, other than the loopback development default.
    for host in re.findall(r'postgres(?:ql)?://[^\s\'"/@:]+:[^\s\'"@]+@([^\s\'"/:]+)', (root / f).read_text()) if f.endswith('.py') else []:
        if host not in ('127.0.0.1', 'localhost'):
            problems.append(f + ' (embedded credentials)')
doc = json.loads((root / 'var/osm_way_designations.json').read_text())
if doc.get('format') != 'maply-osm-way-designations/1' or 'OpenStreetMap' not in str(doc.get('attribution')):
    problems.append('designations format or attribution')
if set(doc) - {'format', 'attribution', 'source_file', 'source_sha256', 'generated_at', 'ways'} or '/' in str(doc.get('source_file')):
    problems.append('designations has unexpected metadata')
if not doc.get('ways') or any(set(w) != {'way_id', 'name', 'highway', 'coords'} for w in doc['ways']):
    problems.append('designations has unexpected way fields')
import gzip
snap = json.loads(gzip.open(root / 'var/route_snapshot.json.gz').read())
if snap.get('format') != 'maply-route-snapshot/1' or set(snap) != {'format', 'content_sha256', 'release', 'loaded_at',
                                                                   'coverage', 'segments', 'edges', 'nodes', 'observations'}:
    problems.append('routing artifact format')
if (root / 'var/osm_pedestrian.json').exists():
    osm = json.loads((root / 'var/osm_pedestrian.json').read_text())
    if osm.get('format') != 'maply-osm-pedestrian/1' or 'OpenStreetMap' not in str(osm.get('attribution')):
        problems.append('OSM pedestrian format or attribution')
if (root / 'var/elevation_samples.json').exists():
    if json.loads((root / 'var/elevation_samples.json').read_text()).get('format') != 'maply-elevation-samples/1':
        problems.append('elevation format')
if (root / 'var/authority_sources.json').exists():
    auth = json.loads((root / 'var/authority_sources.json').read_text())
    if auth.get('format') != 'maply-authority-sources/1' or not all(s.get('attribution') for s in auth.get('sources', {}).values()):
        problems.append('authority sources format or attribution')
if problems:
    sys.exit('stage: refusing: ' + ', '.join(problems))
total = sum((root / f).stat().st_size for f in files)
print(f'staged {len(files)} files, {total / 1e6:.2f} MB, {len(doc["ways"])} OSM ways ({doc["attribution"]}):', file=sys.stderr)
for f in files:
    print('  ' + f, file=sys.stderr)
PY
echo "$dest"
