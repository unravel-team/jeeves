# Jeeves architecture at 2.2.140

This is a historical snapshot. Current releases support only Rex for terminal tabs. For current commands, see [onboarding](../onboarding.md). Jeeves now files project requests without a mode and leaves idle projects quiet.

Read `architecture.html` for the diagram-led tour of commit `90f66f11`. Read `design.html` for the data model, component contracts, failure behavior, risks and coverage. Both pages work offline. Select a figure to enlarge it.

## Rebuild both pages

From the repository root, with Python 3, Node 22 or later, and an installed Chrome, Brave or Chromium browser on macOS:

```sh
python3 docs/architecture/scripts/architecture_diagrams.py --force
node docs/architecture/scripts/render_excalidraw.mjs docs/architecture/diagrams/*.excalidraw
python3 docs/architecture/scripts/build_architecture.py
```

The first command replaces all generated scenes, including hand edits. Omit `--force` to preserve existing scenes. The renderer starts a disposable headless browser, not a personal session. Rendering requires network access to esm.sh for Excalidraw 0.18.0, React 18.3.1 and fonts. It installs no tools. Scratch files stay under `.agents/plans/architecture/render/`.

The final command reads `architecture.src.html` and `design.src.html`, checks source references and page fragments, and embeds the PNGs in `docs/architecture/architecture.html` and `docs/architecture/design.html`. The large generated pages stay on disk, outside version control. Track the source pages, scripts, editable scenes and PNGs.

## Reading order

| Scene and PNG in `diagrams/` | Question answered |
| --- | --- |
| `overview` | Which parts belong to the CLI, selected home, runtime state and external tools? |
| `components` | Where do parsing, shared utilities, intercom and terminal dispatch live? |
| `stored-state` | Which records are shared, and which belong to one session? |
| `event-flow` | How does a change in Beads or an intercom message wake the manager? |
| `request-to-review` | Who can file, edit, review and accept work? |
| `deputies` | How does a deputy take ownership without copying the ledger? |
| `recovery` | What evidence permits startup, teardown or a watchdog alert? |
| `plugins` | Why are installing code, reading a guide and granting a schedule separate operations? |

Dashed containers mark boundaries. Dashed arrows on the request path describe agent instructions rather than automatic dispatch. The figures omit wire encoding, model providers, private transcript contents, rem storage and operator-specific service topology. See `design.src.html` for the contracts behind those boundaries.
