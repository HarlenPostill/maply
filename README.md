# maply

Street accessibility data for Sydney, from collection to routing.

| Folder | What it is | Runs on |
| --- | --- | --- |
| [`tagger/`](tagger/README.md) | The Maply capture, AI tagging and review system: Street View capture, OpenRouter annotation, review workspace, Chrome extension, iOS run monitor. It holds all 52,483 photos and their full annotations. | Your Mac (Docker, `127.0.0.1:8000`) |
| [`atlas/`](atlas/README.md) | The database and route API for consumer products. Street segments, footpath observations, per-side wheelchair grades, a routing graph and verification targets, with no photos or model confidence. | Your Mac (Docker, `127.0.0.1:8765` and `:5434`) |

```
tagger (photos + full annotations, local)  ──  atlas publish  ──▶  atlas (facts only, local)
                                                                      ▲            │
                                                Petal Path players ───┘            └──▶ wheelchair routing
```

Data flows one way, from the tagger into the atlas. Petal Path will write community observations
straight into the atlas, and the atlas's derived views treat them exactly like survey
data. Re-publishing from the tagger, for example after a new capture job, replaces
only the survey layer and never touches player data.

Consumer apps (Petal Path, the routing app) will live alongside these two folders.
