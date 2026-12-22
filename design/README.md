# Design

`design/maply.fig` is the redesign of Petal Path as two native tabs: **Play** (the 3D game) and
**Routes** (step-free walking directions on Maply's survey data). Open it in OpenPencil.

Pages: **Cover** (the idea, principles, what the route API still needs), **Foundations** (colour
variables, slope scale, map lines, type, materials), **Components**, **Screens** (P1 Play, R1–R9
the Routes flow). Screens are 402 × 874 (iPhone 17 Pro). PNGs of every screen are in `exports/`.

The file is generated. Change the scripts and re-run them rather than editing by hand:

| Script | Builds |
|---|---|
| `build/map.py` | `assets/map-hyde-park.png`, the base map (Hyde Park, Sydney) |
| `build/lib.mjs` | Tokens, iOS type ramp, and the helpers every page uses (glass, tab bar, sheets, map, route lines) |
| `build/routes.mjs` | The sample trip: three routes with their slope, evidence and barriers |
| `build/screens.mjs [P1 R4 …]` | The Screens page, and a PNG of each screen |
| `build/system.mjs [cover\|foundations\|components]` | The other pages |
| `build/finish.mjs` | Row labels on the Screens page |

Run from the repo root with OpenPencil open on `design/maply.fig`, then save with
`node design/tools/mcp.mjs '[{"name":"save_document","arguments":{}}]'`. `tools/` is the MCP client
(one writer at a time, through `design/.openpencil.lock`).

Gotchas:

- `@open-pencil/mcp` must match the app version (`openpencil-mcp-http --version`). A mismatch
  leaves the app "not connected".
- Only use a `.fig` that OpenPencil wrote. A file made by another tool embeds an older schema and
  then refuses to save (`Invalid value "RESIZE_TO_FIT_WITH_IMPLICIT_SIZE"`). `build/_blank.mjs`
  writes a clean empty one.
