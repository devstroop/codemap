# 03 — Hybrid Extraction Engine & Developer Config (`uml.toml`)

## 1. Hybrid Extraction & Resolution Strategy

### Tier 1 — Native Zig AST & Tree-sitter C Walkers (Always On)
- **Role:** Instant, zero-config structural extraction across all 7 supported languages (works even on uncompiled or syntax-broken code).
- **How it works:**
  - Uses Zig's native `std.zig.Ast` for Zig and statically linked vendored Tree-sitter C grammars (`vendor/grammars/`) walked directly in `src/extract/treesitter.zig` for Rust, Go, TypeScript, Python, Java, and C++ (with `-Dtreesitter=false` retained for pure-Zig fallback builds).
  - Captures declarations, visibility, fields, methods, generics, imports/re-exports, and full source spans (`line`, `col`, `end_line`, `end_col`), cached at **L1** (`BLAKE3(file_bytes || grammar_ver || engine_ver)` via `src/extract/l1_cache.zig`).
  - Emits per-file `ImportRecord[]` and `UnresolvedRef { req_id, file_node, line, col, kind, raw_target }`.

### Tier 1.5 — Deterministic Import & Scope Graph Resolver (Offline, Pure Zig)
- **Role:** Resolves cross-file module dependencies offline without needing any external LSP binary.
- **How it works:**
  - Builds a workspace module table from Tier 1 `ImportRecord[]` (`@import` in Zig, `use`/`mod` in Rust, relative/barrel `import`/`export` in TypeScript, package paths in Go).
  - Resolves unambiguous cross-file type, inheritance, trait, and import edges deterministically, tagging them `import_resolved`.
  - Passes only genuinely semantic or ambiguous references (generics, trait dispatch, Go implicit interface satisfaction, dynamic call targets) onward to Tier 2.

### Tier 2 — On-Demand LSP Client (Selective Semantic Enrichment)
- **Role:** Resolves remaining semantic ambiguities *only where Tier 1 + Tier 1.5 need compiler-grade type checking*.
- **Protocol Flow:**
  1. Group remaining `UnresolvedRef` records by `(language, workspace_root)` and check **L2** cache (`BLAKE3(file_hash || dep_closure_hash || lsp_ver)`).
  2. Spawn the configured LSP server (`zls`, `rust-analyzer`, `gopls`, `typescript-language-server`, `pyright-langserver`, `jdtls`, `clangd`) over stdio JSON-RPC 2.0.
  3. Complete `initialize` → `initialized`, then send **`textDocument/didOpen`** only for the minimal set of files containing unresolved refs.
  4. Issue targeted requests:
     - `textDocument/definition` / `textDocument/typeDefinition` → resolves exact target `EntityId`
     - `typeHierarchy/supertypes` & `subtypes` → resolves inheritance & trait hierarchies
     - `textDocument/implementation` → resolves Go/TS structural interface satisfaction & trait impls
     - `callHierarchy/outgoingCalls` → powers sequence & N-hop trace views
  5. Collect responses with bounded timeout (`lsp_timeout_ms`), send `shutdown` → `exit`, and apply patches in ascending `req_id` order.
- **Graceful Degradation:** If `--no-lsp` is passed or no server is installed, Tier 2 is skipped; remaining edges stay labeled `syntactic_heuristic` or `unresolved` (failing with exit code `4` only when `--strict` is set).

### Future Extensions (Deferred)
- **Tier 3 — SCIP Index Ingest:** Pre-computed `.scip` binary indexes for 100k+ file monorepos.
- **Optional `libclang`:** Escape hatch for macro-heavy C/C++ codebases.

---

## 2. Declarative Developer Config (`uml.toml`)
Checked into the repository root so architecture views and guardrail rules are reproducible, reviewable, and shared across the team.

```toml
[project]
name = "codemap"
root = "."
languages = ["zig", "rust", "typescript", "go"]
respect_gitignore = true

[extract]
mode = "hybrid"                 # "syntax-only" | "hybrid" | "scip"
lsp_timeout_ms = 5000
scip_indexes = []               # optional paths to .scip files

[paradigm.rust]
merge_inherent_impls = true
enum_stereotype = "sum-type"
trait_stereotype = "trait"

[paradigm.go]
infer_implicit_interfaces = true

# --- NAMED VIEWS (Multiple diagrams from one indexed IR) ---

[views.architecture_overview]
mode = "c4-rollup"              # "clustered" | "flat" | "c4-rollup" | "n-hop-slice" | "sequence"
lod = "L0"                      # L0 (modules) | L1 (types) | L2 (public API) | L3 (internals)
include = ["src/**"]
exclude = ["tests/**", "**/generated/**"]
transitive_reduction = true
collapse_external = true

[views.core_domain_uml]
mode = "clustered"
lod = "L2"
include = ["src/ir/**", "src/view/**"]
visibility = "public"           # "public" | "package" | "all"
edges = ["inherits", "implements", "composes", "aggregates", "associates"]
aggregate_multi_edges = true    # fold multiple field refs into 1 labeled edge
group_depth = 2                 # folder nesting depth for cluster boxes

[views.extract_trace]
mode = "n-hop-slice"
entry_symbols = ["extract::Pipeline::run"]
max_hops = 3
edges = ["calls", "depends_on"]

# --- ARCHITECTURAL GUARDRAILS (CI Linter) ---

[guardrails]
forbid_cycles = true
deny = [
  "src/ir/** -> src/emit/**",
  "src/view/** -> src/extract/**"
]

# --- OUTPUT & CI DRIFT ---

[output]
dir = "docs/diagrams"
emit_scene_ir = true            # writes .scene.json with deterministic hash
adapters = ["d2", "mermaid"]    # d2 | mermaid | plantuml | dot
```

## 3. CLI Surface
- `codemap init` — scaffolds a starter `uml.toml`.
- `codemap gen [--view <name>] [--no-lsp] [--no-cache] [-j <N>]` — generates configured Scene IR and external diagram files.
- `codemap check [--fail-on-drift] [--explain-drift] [--json] [--no-lsp]` — verifies `[guardrails]` deny/cycle rules and checks committed Scene IR against current source in CI.
- `codemap diff [--json] [--no-lsp]` — reports structural drift between committed `.scene.json` baselines and the current codebase.
- `codemap explain <view> [--no-lsp]` — reports why entities or edges were filtered, folded, or reduced.
- `codemap inspect <symbol> [--no-lsp]` — prints physical parent, logical parent, and all resolved incoming/outgoing edges for debugging.
