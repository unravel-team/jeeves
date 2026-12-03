# Jeeves Zig architecture and detailed design

Read `architecture.html` for the diagram-led overview. Read `design.html` for
stored fields, component interfaces, failure behavior, test owners, risks, and
coverage. Both built pages work offline as single files.

These documents describe the Zig runtime at `eb750b96`. The recovery sections
include changes through `cb325fcf`. The plugin and release sections describe the 2.0 cutover. The pages do not describe the Go package layout
or an operator's deployment.
Source references name files in this repository. They are printed paths rather
than checkout-dependent links, so copied pages remain readable.

## Files

- `architecture.src.html`: Full Jeeves 2.0 map at `51e97d66`, with eight supporting diagrams and known limits.
- `design.src.html`: Detailed design in reference order: summary, architecture,
  data model, component specifications, risks, and coverage.
- `diagrams/*.excalidraw`: Editable Excalidraw scenes.
- `diagrams/*.png`: Rendered figures beside their scenes.
- `scripts/architecture_diagrams.py`: Scene definitions adapted from the Go
  repository's architecture generator.
- `scripts/excalidraw_kit.py`: Scene kit from the Go implementation. It uses Excalifont, rounded boxes, no roughness, semantic
  colors, dashed boundaries, and design-note cards.
- `scripts/render_excalidraw.mjs`: Disposable headless Chromium renderer.
- `scripts/build_architecture.py`: Offline image inliner and resource checks,
  adapted from the Go implementation.

The sources, scripts, scenes, and PNGs are tracked. Each built HTML page exceeds
1 MB because it contains all nine PNGs. The built pages are ignored. Rebuild
both pages before copying them for review.

## Regenerate scenes, PNGs, and pages

Run these commands from the repository root:

```sh
python3 docs/architecture/scripts/architecture_diagrams.py
node docs/architecture/scripts/render_excalidraw.mjs docs/architecture/diagrams/*.excalidraw
python3 docs/architecture/scripts/build_architecture.py
```

The scene generator preserves existing files to avoid losing manual edits.
After changing generated definitions, explicitly replace the affected scenes:

```sh
python3 docs/architecture/scripts/architecture_diagrams.py components recovery --force
node docs/architecture/scripts/render_excalidraw.mjs docs/architecture/diagrams/components.excalidraw docs/architecture/diagrams/recovery.excalidraw
python3 docs/architecture/scripts/build_architecture.py
```

To replace all generated scenes, omit the names and retain `--force`.
Scene names are `jeeves-2.0-full-architecture`, `overview`, `components`, `stored-state`, `event-flow`,
`request-to-review`, `deputies`, `recovery`, and `maintenance-learning`.

Use existing Python 3, Node 22 or later with global fetch and WebSocket, and an
installed Chromium browser. The renderer detects Google Chrome, Brave, then
Chromium at their standard macOS paths. It starts its own headless browser and
profile. It never connects to a personal browsing session. Scratch render pages
and profiles remain under `.agents/plans/architecture/render/` for diagnosis.
It closes the browser process after success or failure.

Rendering fetches Excalidraw 0.18.0, React 18.3.1, and font assets from esm.sh
inside that disposable browser. Only synthetic diagram text enters the render
page. No Node or Python package is installed. The dependency graph is
version-pinned, not vendored or integrity-locked. If a browser or asset is
unavailable, ask the coordinator before installing anything.

The page build is offline. It inlines existing PNGs, checks PNG signatures,
source-file references, HTML IDs, and table-of-contents fragments. It rejects
external script, stylesheet, or media dependencies. The outputs are:

- `docs/architecture/architecture.html`
- `docs/architecture/design.html`

The source pages use system fonts. Diagrams already contain rendered Excalifont
text. Click a figure, or focus it and press Enter or Space, to enlarge it.
Escape closes the full-size view. Built pages need no checkout, server, or CDN.

## Diagram scope and reading choices

| Figure | What it shows |
| --- | --- |
| `jeeves-2.0-full-architecture` | End-to-end review map: local and remote entry, terminal sessions, events, package code, grants, and visible review workers. |
| `overview` | Operator, Zig executable, visible agents, home, runtime state, and external tools. |
| `components` | Zig parsing, shared Runtime/Instance, domain files, and process boundaries. |
| `stored-state` | Ledger, reports, streams, checkpoints, receipts, locks, and namespaces. |
| `event-flow` | Beads selection, watcher, heartbeat, append, output, cursor, and manager Monitor. |
| `request-to-review` | Local/remote intake, manager triage, worker brief, intercom, and review. |
| `deputies` | Epic/folder transfer, isolated runtime state, shared ledger, and release. |
| `recovery` | Host-wide startup grace, stop and restart with shared teardown, watchdog admission, and the Herdr launch brake. |
| `maintenance-learning` | Bounded inventories, operator review, admitted learning, and private extraction. |

The eight supporting figures expand individual routes from the master map. Solid flow arrows show
CLI effects. Dashed action arrows in request/review and learning show agent
instructions, not an automatic worker scheduler. Dashed containers show
boundaries. Dashed state links do not imply a database transaction.

Not drawn: broker wire internals, model/provider internals, rem storage,
credential values, private configuration, transcripts, and operator service
topology. Those belong to external tools or private deployments. The design
records the consequences of incomplete evidence and the proof needed for
stronger claims. No runtime design or permission policy changes accompany
these documents.

## Update and validate

1. Read the current Zig owners, embedded guides, and executable contract tests.
   Treat port logs and the Go ownership map as historical evidence.
2. Update field writers/readers, failure ordering, and test references in
   `design.src.html`. Update affected architecture explanations and scenes.
3. Regenerate deliberately, render, inspect the PNGs, and build both pages.
   The inliner checks paths and resources, not whether prose is true.
4. Run `make format`, `make check`, and `make test`, in that order.
The optional browser renderer loads React, React DOM, Excalidraw, and its font assets from a CDN. The renderer uses those assets to produce the diagram PNGs. Jeeves does not include the browser libraries in its release archives.

Normal quality gates do not render diagrams or fetch diagram dependencies.
No documentation command installs Jeeves, starts a manager, publishes a release,
or updates a live home. Commit documentation in small `docs(architecture)`
changes. Copying into an operator's review collection is the coordinator's step.
