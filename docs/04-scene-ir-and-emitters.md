# 04 — Diagram Scene IR & External Engine Contract

Separating **View Projection** from **Layout & Rendering** via a versioned **Diagram Scene IR** keeps `codemap` focused strictly on deterministic structural mapping and verification while allowing external rendering, preview, and IDE validation engines to match diagrams back to exact source code.

## 1. Bidirectional Code-Matching Contract (`SceneIR`)

The Scene IR is a pure, deterministic, layout-independent JSON contract (zero `x`/`y` coordinates, zero timestamps, zero host-specific paths) designed for two consumers:
1. **External Renderers** — read `clusters`, `nodes`, `compartments`, `stereotypes`, and `edges` to lay out and paint UML diagrams.
2. **External Code Validators** — read `sources` (`rel_path -> blake3`), stable `canonical_id` handles, full `source_ref` ranges, and edge `resolution` tags to verify whether a visual diagram still matches live source files on disk.

```json
{
  "schema_version": "0.1.0",
  "diagram_kind": "class",
  "view_name": "core_domain_uml",
  "mode": "clustered",
  "direction": "TB",
  "config_hash": "blake3:...",
  "content_hash": "blake3:...",
  "sources": {
    "src/ir/root.zig": "blake3:..."
  },
  "clusters": [
    {
      "id": "cluster:src/ir",
      "parent_id": null,
      "label": "src/ir",
      "kind": "folder"
    }
  ],
  "nodes": [
    {
      "id": "ent:...",
      "cluster_id": "cluster:src/ir",
      "title": "SemanticGraph",
      "stereotypes": ["struct"],
      "source_ref": {
        "path": "src/ir/root.zig",
        "line": 14,
        "col": 1,
        "end_line": 98,
        "end_col": 2
      },
      "compartments": [
        { "kind": "fields", "items": ["+ entities: EntityPool", "+ edges: EdgePool"] },
        { "kind": "methods", "items": ["+ freeze(alloc): FrozenGraph"] }
      ]
    }
  ],
  "edges": [
    {
      "id": "edge:...",
      "from": "ent:...",
      "to": "ent:...",
      "kind": "composes",
      "label": "entities",
      "multiplicity": "1..*",
      "resolution": "import_resolved"
    }
  ]
}
```

### Stability & Verification Guarantees
- **Line-Independent Identity:** Node IDs are derived from `BLAKE3(pkg || rel_path || fqn || kind)` — never line numbers — so adding comments or shifting lines never breaks external engine bindings.
- **Fast Local Freshness Check:** External engines can hash files listed in `sources` locally to detect stale nodes without invoking `codemap` on every edit.
- **Structured Drift & Diff Feeds:** When a diagram is stale, external engines invoke `codemap check --fail-on-drift --explain-drift --json` or `codemap diff <base>..<head> --json` to retrieve exact added/removed/changed entities and edges.
- **Out-of-Band Telemetry:** Timings, arena RSS, and LSP wire logs live exclusively under `.codemap/telemetry/` so `.scene.json` stays bit-identical across runs and operating systems.

## 2. External Diagram Emitters (`src/emit/`)
Thin, stateless serializers translate Scene IR deterministically into standard diagram languages consumed by external rendering and preview engines:
- **D2 (`d2`):** Nested physical/logical clusters + `shape: class` UML compartments.
- **PlantUML (`plantuml`):** Native UML notation (visibility icons, stereotypes, multiplicities, package nesting).
- **Mermaid (`mermaid`):** Native GitHub/GitLab Markdown preview support (`classDiagram` / `sequenceDiagram`).
- **Graphviz DOT (`dot`):** Fast structural graphs for large dependency rollups.

## 3. Rendering Delegation
`codemap` intentionally does **not** include a built-in layout engine, SVG renderer, or interactive preview server. Teams render emitted `.d2`, `.mmd`, `.puml`, and `.dot` files—or consume `.scene.json` directly—using their preferred external tools and IDE extensions.
