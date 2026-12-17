# 01b — Data Flow Diagrams (DFD Level 0 – Level 2)

This document formalizes the data flows, system boundaries, processes, and data stores of `codemap` as a **headless, deterministic code-to-UML compiler and verifier**.

External rendering, layout, and preview engines sit **outside** the `codemap` boundary and interact strictly through versioned, content-addressed contracts (`.scene.json`, text UML adapters, and machine-readable diagnostics).

## DFD Level 0 — System Context

```mermaid
flowchart LR
    Repo["Source Repository<br/>(Code + .gitignore + uml.toml)"]
    DevCI["Developer / CI Pipeline"]
    LSP["Local LSP Servers<br/>(zls, rust-analyzer, gopls, tsserver)"]
    ExtRender["External Rendering &<br/>Preview Engines<br/>(OpenPencil, D2, Mermaid, PlantUML, DOT)"]
    ExtVal["External Validators & IDEs<br/>(Code-to-UML Matchers, PR Bots)"]

    Core(("0.0<br/>codemap<br/>Deterministic<br/>Architecture Compiler"))

    Repo -- "Source files, manifests, uml.toml" --> Core
    DevCI -- "CLI commands & flags (gen, check, diff, explain, inspect)" --> Core
    Core -- "Exit codes 0-4, SARIF 2.1.0, JSON/MD diffs" --> DevCI

    Core -- "JSON-RPC 2.0 (didOpen, definition, typeHierarchy, impl, callHierarchy)" --> LSP
    LSP -- "Resolved Locations & Hierarchy Patches" --> Core

    Core -- "Canonical .scene.json (v0.1+) & .d2/.mmd/.puml/.dot" --> ExtRender
    Core -- "Source spans, file hashes, drift diffs (--json)" --> ExtVal
    ExtVal -- "Freshness & span checks against live code" --> Repo
```

### Boundary Contract
- **`codemap` owns:** parsing, import/scope resolution, selective LSP resolution, stable `BLAKE3` symbol IDs, view projection, architectural guardrails, structural diffs, and canonical emission.
- **External engines own:** layout algorithms, orthogonal routing, typography, styling, interactive zoom/pan, and manual visual overrides.

## DFD Level 1 — End-to-End Pipeline & Data Stores

```mermaid
flowchart TB
    Repo["Source Repository + uml.toml"]
    LSP["Local LSP Servers"]
    Ext["External Renderers, Validators & CI"]

    P1(("1.0<br/>Config & Workspace<br/>Loader"))
    P2(("2.0<br/>Hybrid Extractor &<br/>Resolver"))
    P3(("3.0<br/>IR Normalizer &<br/>Freezer"))
    P4(("4.0<br/>View & Reduction<br/>Projector"))
    P5(("5.0<br/>Guardrail & Drift<br/>Verifier"))
    P6(("6.0<br/>Scene IR & Text<br/>Emitters"))

    D1[("D1: L1 AST Cache<br/>.codemap/cache/l1")]
    D2[("D2: L2 Semantic Cache<br/>.codemap/cache/l2")]
    D3[("D3: Frozen SoA IR<br/>(in-memory ir_arena)")]
    D4[("D4: L3 Scene Cache<br/>.codemap/cache/l3")]
    D5[("D5: Committed Baseline<br/>docs/diagrams/*.scene.json")]
    OOB[("Out-of-Band Telemetry<br/>.codemap/telemetry/")]

    Repo -- "uml.toml, .gitignore, source bytes" --> P1
    P1 -- "Validated Config + config_hash + Sorted FileQueue" --> P2

    P2 <-- "Read/Write FileSymbols (key: file_hash + grammar_ver)" --> D1
    P2 <-- "Read/Write ResolvedPatches (key: file_hash + dep_hash + lsp_ver)" --> D2
    P2 <-- "JSON-RPC 2.0 (unresolved refs only)" --> LSP
    P2 -- "Deterministic ExtractedBundle + Patches" --> P3

    P3 -- "BLAKE3 IDs + total-order sort + freeze()" --> D3

    D3 -- "Read-only SoA pools" --> P4
    D3 -- "Read-only SoA pools" --> P5
    P4 -- "Projected SceneIR + DropRecords" --> P6
    P4 -- "Live SceneIR" --> P5

    P5 <-- "Committed .scene.json" --> D5
    P5 -- "Guardrail violations, SCC cycles, semantic drift diff, SARIF" --> Ext

    P6 <-- "Read/Write Canonical SceneIR" --> D4
    P6 -- ".scene.json + .d2 / .mmd / .puml / .dot" --> Ext

    P2 -. "Resolution stats, LSP timings" .-> OOB
    P4 -. "DropRecord provenance" .-> OOB
    P1 -. "Stage timings, Arena RSS" .-> OOB
```

### Determinism Firewall
All dashed flows into `Out-of-Band Telemetry` (timings, arena RSS, LSP latencies, wire logs) are strictly isolated from `D3` (Frozen SoA IR) and `6.0` (Scene IR & Emitters). No timestamp, wall-clock duration, or absolute host path ever enters `.scene.json` or emitted UML text.

## DFD Level 2A — Extraction & 3-Tier Resolution (`Process 2.0`)

This diagram introduces **Tier 1.5 (Deterministic Import & Scope Graph Resolver)** between per-file Tree-sitter parsing and external LSP calls. Tier 1.5 resolves 80–90% of cross-file dependencies offline (`import_resolved`) without spawning any language server.

```mermaid
flowchart LR
    FQ["Sorted FileQueue<br/>(file_id, rel_path, bytes, blake3)"]
    D1[("D1: L1 AST Cache")]
    D2[("D2: L2 Semantic Cache")]
    LSP["Local LSP Server<br/>(per lang + root)"]

    P21(("2.1<br/>Tier 1: Tree-sitter<br/>+ .scm Queries<br/>(-j N parallel)"))
    P22(("2.2<br/>Tier 1.5: Static Import<br/>& Scope Resolver<br/>(offline, pure Zig)"))
    P23(("2.3<br/>Tier 2: Selective LSP<br/>Client<br/>(didOpen + batched RPC)"))
    P24(("2.4<br/>Deterministic<br/>Patch Merger"))

    Out["Canonical ExtractedBundle<br/>→ Process 3.0 (IR Freezer)"]

    FQ -- "Per-file slice" --> P21
    P21 <-- "L1 lookup/store" --> D1
    P21 -- "Per-file Symbols, Members,<br/>Imports & UnresolvedRefs" --> P22

    P22 -- "Resolved local & import edges<br/>(ast_local / import_resolved)" --> P24
    P22 -- "Remaining semantic refs<br/>(generics, traits, implicit impls, calls)" --> P23

    P23 <-- "L2 lookup/store" --> D2
    P23 -- "initialize → initialized →<br/>didOpen(touched) → RPCs → shutdown" --> LSP
    LSP -- "Location / LocationLink / Hierarchy" --> P23
    P23 -- "patches[req_id] (exact_lsp / unresolved)" --> P24

    P24 -- "Merged in ascending (file_id, req_id)" --> Out
```

### Resolution Precedence
1. `exact_lsp` (or future `exact_scip`) — compiler-verified target `EntityId`
2. `ast_local` — same-file AST scope match
3. `import_resolved` — Tier 1.5 static module/import graph match (`@import`, `use`, `import`, Go package)
4. `syntactic_heuristic` — fallback name match when LSP is unavailable
5. `unresolved` — preserved for `--strict` checks and external confidence reporting

## DFD Level 2B — External Engine Validation & Code-Matching Loop

Shows how an external rendering/preview engine validates a diagram against live source code and matches visual nodes/edges back to exact code spans.

```mermaid
flowchart LR
    Scene[("Committed / Generated<br/>.scene.json")]
    Code["Live Source Files<br/>on Disk"]
    Engine["External Render /<br/>Preview Engine"]
    Check(("codemap check<br/>--fail-on-drift<br/>--explain-drift --json"))
    Diff(("codemap diff<br/>base..head --json"))

    Scene -- "1. Load clusters, nodes, edges,<br/>canonical_id, source_ref, sources{path: blake3}" --> Engine
    Code -- "2. Fast local hash check<br/>against sources{path: blake3}" --> Engine
    Engine -- "3. Highlight stale nodes or<br/>jump-to-span (path:start_line:col..end)" --> Code

    Engine -- "4. Trigger verification when stale" --> Check
    Code --> Check
    Scene --> Check
    Check -- "5. Structured DriftReport JSON<br/>(added/removed/changed entities & edges)" --> Engine

    Code --> Diff
    Scene --> Diff
    Diff -- "6. Commit/PR structural delta JSON" --> Engine
```
