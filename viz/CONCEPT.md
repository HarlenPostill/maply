# Sydney Footpath Material Map: Concept

As of 8 December 2026. Living version: [Claude Doc](https://claude.ai/artifact/FBsV2QFWczjGa4WE35ytRh).

## Concept

We will map the City of Sydney using only the surface material of each footpath
side, coloured by what it is made of. From a distance the city reads like woven
fabric: wide fields of grey concrete, dark asphalt, warm brick and sandstone where
the heritage precincts are.

The piece is for information only. It doesn't argue a thesis, tell a story or
recommend action. It shows what the survey recorded and makes clear what the
survey doesn't know.

- **Unit:** one footpath side, about 5 m off the street centreline. Each survey
  photo covers its own stretch.
- **Coverage:** 436 km of street centreline, 6,214 segments, about 52.5k photos
  that the model labelled.
- **Medium:** a 2D web map first. A 3D version is optional and comes later.

## Why surface material

Of everything the survey records, surface material is the most reliable. Nearly
every footpath section has a value, and a camera on the road can actually see it.

Concrete covers 70% of labelled footpath sections (the ten most common surface
values, from 56,712 label files, `footpath_section` features):

| Material | Sections | Share |
| --- | ---: | ---: |
| Concrete | 34,664 | 69.9% |
| Asphalt | 7,687 | 15.5% |
| Concrete pavers | 2,856 | 5.8% |
| Pavers (unspecified) | 1,803 | 3.6% |
| Brick pavers | 1,523 | 3.1% |
| Stone slabs | 944 | 1.9% |
| Stone setts | 62 | 0.12% |
| Earth | 43 | 0.09% |
| Timber | 24 | 0.05% |
| Compacted aggregate | 15 | 0.03% |

Concrete is so common that the map has to be designed to keep the rarer materials
visible. Sandstone setts, timber and gravel are few, but they mark heritage lanes,
parks and boardwalks. Counts are per footpath section, not per metre. The data
build will convert them to kilometres.

## Signals we left out or downgraded

An independent review tested other signals as the main subject of the map. None
of them can carry it. They can appear only as secondary layers, or not at all.

| Signal | What the data shows | Decision |
| --- | --- | --- |
| Hazards | 2,283 in total, mostly street objects: tree 393, bin 363, pole 314, construction 296. Only 23 cracks, 40 raised roots and 3 holes. About half are marked temporary. | Not a main layer |
| Slope from photos | Present on 1,332 of about 49.6k footpath sections, and 96% of those are "apparently level" | Drop. Use the elevation model (DEM) for any grade layer, and label it as a model |
| DEM grade | Catches about 52% of the council's Navability steep paths | Optional layer, labelled as an estimate |
| Model confidence | 0.90 at the 5th percentile, 0.95 at the median | Don't map it. It doesn't vary enough to mean anything |
| Kerb ramp joins | 546 of 552 read "flush". The photos can't resolve a small lip | Don't map ramp quality |
| Footpath absent | Often the far side of a divided road | Show as "no footpath recorded", never as a barrier |
| Imagery age | 29% undated, more than half of the dated photos from 2021 or earlier | Show as missing or uncertain data |
| Review provenance | 26 human reviews. The rest is the model's output | State this in the legend |

## Build plan

We build the 2D map first and add other layers only once it reads well.

1. **Data build.** Join each label to its photo, side and segment. Each photo
   covers the part of the side's 5 m offset line nearest to it, so changes in
   material along a street appear where they happen. Output vector tiles and a
   summary file of kilometres per material.
2. **Map in 2D (MapLibre).** Colours that look like the materials: concrete grey,
   near-black asphalt, warm brick, sandstone ochre, green for grass and earth.
   Lines are thin and change with zoom. Rare materials (stone setts, timber,
   metal grating) stay visible even where concrete dominates.
3. **Gaps shown honestly.** Sides with no imagery, no footpath recorded, or old
   imagery get hatching or are left blank, never a material colour. The legend
   gives kilometres per material and the age of the imagery.
4. **Zooming in.** At city scale you see colour fields. On a street you see each
   photo's stretch. Clicking a stretch shows the photo, the model's evidence text
   and the imagery month.
5. **Optional layers.** Texture (smooth to very rough), concrete finish (broom,
   exposed aggregate, stamped), stairs, lifts and signals from the authority
   sources.
6. **Optional 3D.** The same ribbons over terrain and building outlines, only
   after the 2D map works.
7. **Accessible companion.** A table of the material mix in kilometres for each
   suburb and street, readable with a screen reader.

## Sources, decisions and open questions

The app lives in `viz/` on branch `viz-accessibility`, starting from
`routing-perf-and-sources`. That branch has the stairs, lifts, signals and DEM
grade code. The app reads every data source read-only.

| Source | Contents |
| --- | --- |
| `tagger/data/jobs/city-of-sydney-divided-roads-fixed/labels` | 56,712 label files from the model (52,483 unique photos): material, texture, finish, evidence text, image regions |
| `shots.csv` | 58,314 survey points: latitude, longitude, heading, pitch, field of view, street, side |
| `tagger/data/accessibility/*.json` | Column snapshot: segments, photos, features, imagery month |
| `atlas/var/elevation_samples.json` | Elevation (DEM) samples along lines |
| `atlas/var/authority_sources.json` | TfNSW signals, City of Sydney stairs and lifts |
| `atlas/var/osm_pedestrian.json` | OSM pedestrian ways and nodes |

**Decisions made**

- The map shows information only. No thesis and no story.
- Footpath surface material is the main layer.
- Hazards, model confidence and slope from photos are not main layers.

**Open questions**

- [ ] 4,229 photos have more than one label file. Use the newest label for each,
      or the label that was reviewed?
- [ ] How many colours? There are 18 material values. Merge the rare ones into
      families, or give each its own colour?
- [ ] Where are the suburb boundaries for the companion table, and what is their
      licence?
- [ ] Should the photos shown when you click a stretch blur faces and number
      plates first?
