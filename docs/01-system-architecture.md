# 01 — System Architecture & Pipeline Topology

`codemap` is a **headless, deterministic code-to-UML compiler and verifier** structured as a **5-stage pipeline**. Each stage consumes an immutable input from the previous stage, runs inside its own scoped memory arena, and emits a canonically sorted artifact for external rendering, preview, and code-validation engines.

> See [01b — Data Flow Diagrams](01b-data-flow-diagrams.md) for formal **DFD Level 0 (System Context)**, **DFD Level 1 (Pipeline & Data Stores)**, **DFD Level 2A (Extraction & Tier 1.5 Resolution)**, and **DFD Level 2B (External Validation Loop)**.

## System Boundary
- **`codemap` owns truth:** AST/semantic extraction, offline import/scope resolution, selective LSP enrichment, stable `BLAKE3` canonical IDs, view projection, architectural guardrails, structural diffs, and canonical emission (`.scene.json` + D2/Mermaid/PlantUML/DOT).
- **External engines own presentation:** layout, orthogonal routing, styling, interactive canvas, and visual overrides.

## High-Level Pipeline
1. **Stage 01 — Inputs & Config (`src/workspace/`, `src/config/`)**
   - Discovers workspace roots (Zig, Cargo, npm/pnpm, Go modules, Python `pyproject.toml`, Java Maven/Gradle, generic git repos).
   - Walks files deterministically in lexicographical POSIX path order, honoring `.gitignore` and `uml.toml` include/exclude globs.
   - Parses and validates `uml.toml` and computes `config_hash` (`BLAKE3`).
   - Computes content hashes per file to support incremental L1–L3 caching in `.codemap/cache/`.

2. **Stage 02 — Hybrid Extraction & Resolution (`src/extract/`)**
   - **Tier 1 (Native Zig AST + Tree-sitter C Walkers):** Parses each file in parallel (`-j N`) into a per-file scratch arena (L1 cached in `src/extract/l1_cache.zig`), using `std.zig.Ast` for Zig and vendored Tree-sitter C grammars (`vendor/grammars/`) walked directly in Zig (`src/extract/treesitter.zig`) for Rust, Go, TypeScript, Python, Java, and C++ (with `-Dtreesitter=false` fallback).
   - **Tier 1.5 (Deterministic Import & Scope Graph Resolver):** Pure-Zig offline resolver that links cross-file imports (`@import`, `use`/`mod`, `import`/`export`, Go packages) without spawning an LSP server, tagging resolved edges as `import_resolved`.
   - **Tier 2 (On-Demand LSP Client):** Spawns configured language servers per `(language, workspace_root)`, sends `initialize` → `initialized` → `textDocument/didOpen` (only for files with remaining unresolved refs), pipelines `definition`, `typeDefinition`, `typeHierarchy`, `implementation`, and `callHierarchy` requests (L2 cached), and merges patches by ascending `req_id`. Degrades gracefully when `--no-lsp` is set or no server is installed.
   - **Future Extensions (Deferred):** Tier 3 SCIP binary index ingest for 100k+ file monorepos, optional `libclang` for C/C++ macros, and functional language packs.

3. **Stage 03 — Canonical Semantic IR (`src/ir/`)**
   - **Containment & Graph Store:** Stores every container (`workspace → package → directory → file → module`) and declaration (`struct`, `class`, `trait`, `interface`, `enum_sum`) in one `nodes` pool connected by `parent: NodeId`, with typed relationships in `edges`.
   - **Paradigm Profile Mapper:** Normalizes language-specific syntax into canonical nodes and stereotypes (e.g., merging Rust `struct` + inherent `impl` blocks, linking Go structs to structural interfaces, tagging sum types).
   - **Determinism Normalizer:** Assigns Canonical IDs (`BLAKE3`), sorts all node/member/edge tables lexicographically, remaps indices, and freezes the IR as read-only.

4. **Stage 04 — View, Lens & Guardrail Engine (`src/view/`, `src/guardrail/`)**
   - **View & Lens Projector:** Evaluates each named `[views.<name>]` in `uml.toml`, projecting the frozen Semantic IR by controlling containment depth and slicing:
     - `clustered` (UML nested inside folder/package boundaries by `group_depth`; legacy alias `physical-clustered`)
     - `flat` (flat unclustered symbol graph; legacy alias `pure-logical`)
     - `c4-rollup` (folders/packages collapsed into public API boundary nodes with dependency counts)
     - `n-hop-slice` (focused call/dependency slice starting from focal entry symbols)
     - `sequence` (ordered call-hierarchy lifeline traces)
   - **LOD & Spaghetti Killer:** Applies detail level (`L0`–`L3`), visibility filters, external/stdlib stub folding, multi-edge aggregation (`1..*`), and optional transitive reduction.
   - **Arch Guardrails & Drift Checker:** Evaluates `deny`/`allow` boundary rules, detects circular module dependencies (Tarjan SCC), and compares generated Scene IR hashes against committed artifacts (`--fail-on-drift`).

5. **Stage 05 — Diagram Scene IR & External Emitters (`src/scene/`, `src/emit/`)**
   - **Versioned Diagram Scene IR (`v0.1.0`):** Serializes the projected diagram into a clean, layout-independent `.scene.json` contract containing compound clusters, UML node compartments, stereotypes, styled edges, and `{ schema_version, config_hash, content_hash }`.
   - **External Diagram Emitters:** Translates Scene IR deterministically to **D2**, **PlantUML**, **Mermaid**, and **Graphviz DOT** for external rendering and preview engines.

## Repository Source Layout
See [`10-module-map-cli-and-sequence.md`](./10-module-map-cli-and-sequence.md) for the authoritative `src/` module tree, dependency layering rules, and CLI specification.

## Arena & Memory Lifecycle Strategy
- **`workspace_arena`:** Lives for the CLI invocation; holds interned strings, normalized relative paths, and parsed `uml.toml`.
- **`parse_scratch_arena`:** Reset after each file is parsed so AST/extraction memory stays bounded regardless of repository size.
- **`ir_arena`:** Holds the frozen Canonical Semantic IR (SoA arrays of `Node`, `MemberNode`, `EdgeNode`).
- **`view_arena`:** Created and destroyed per named view projection, keeping peak memory flat when generating many diagrams in one run.
