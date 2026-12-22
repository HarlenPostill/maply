# Sydney footpath fabric

A map of the City of Sydney's footpaths coloured by surface material, from the
Maply survey. See [CONCEPT.md](CONCEPT.md) for the reasoning and decisions.

```sh
npm install
npm run data   # builds public/data/ from the local dataset (read-only, ~10 s)
npm run dev    # http://127.0.0.1:5180
```

- `scripts/build_data.py` reads the tagger snapshot, label files and `shots.csv`
  from the main workspace's `tagger/data/`, and `atlas/var/authority_sources.json`.
  It never writes to them. Output in `public/data/` is gitignored.
- Each footpath side is drawn 5 m off the centreline and split into stretches,
  one per survey photo. The build checks that each camera faces the side it is
  drawn on (99.95% agree).
- The dev server serves photos read-only at `/media/{thumbs,images}/…` from the
  survey job folder. Nothing is copied.
- Colour by material, texture, concrete finish or imagery year. Click a stretch
  for its photo and the model's evidence. **Street table** is the same data as
  an accessible table.
- Basemap: OpenFreeMap vector tiles (water, parks, buildings, street names).
