# codemap

A fast, deterministic codebase architecture mapper written in **Zig (`0.17.0`)**.

`codemap` turns polyglot repositories into a canonical single-plane structural graph of your modules, symbols, and dependencies. From a single reproducible pass, it generates living architecture diagrams (D2, Mermaid, PlantUML, Graphviz DOT), enforces layer boundaries and cycle rules in CI, and catches architectural drift against a versioned **Scene IR (`v0.1.0`)** — without bundling a renderer or guessing at layout.

---

## Key Features

- **7-Language Polyglot Extraction**:
  - **Tier 1 (Offline Syntax):** Native `std.zig.Ast` for Zig plus vendored **Tree-sitter** C grammars for Rust, Go, TypeScript, Python, Java, and C++ executed across a lock-free parallel worker pool (`-j N`), with optional `-Dtreesitter=false` fallback.
  - **Tier 1.5 (Offline Cross-File Imports):** Deterministic import/include resolution across all 7 languages (`@import`, `use crate::`/`super::`/`self::`, Go package imports, relative/package JS/TS & Python imports, Java imports, and C++ `#include "..."`).
  - **Tier 2 (Live LSP):** Pipelined JSON-RPC 2.0 stdio LSP multiplexer (`zls`, `rust-analyzer`, `gopls`, `typescript-language-server`, `pyright-langserver`, `jdtls`, `clangd`) with per-file L2 binary response caching.
- **Deterministic Compiler Pipeline**:
  1. `config` & `workspace` — `uml.toml` parsing (multi-line arrays & `BLAKE3` `config_hash`), pruned deterministic directory walking, and L1–L3 content-addressed `.codemap/cache/` (`--no-cache` to bypass).
  2. `extract` — Parallel Tier 1 extraction + Tier 1.5 import resolution + Tier 2 LSP multiplexer.
  3. `ir` — Single-plane dense `u32` Structure-of-Arrays `SemanticGraph` (`nodes`, `members`, `edges`) with paradigm merging and canonical `freeze()`.
  4. `view` & `guardrail` — 5 view modes (`clustered`, `flat`, `c4-rollup`, `n-hop-slice`, `sequence`), `L0`–`L3` LOD, `DropRecord` provenance, Tarjan SCC cycle checks, and CI drift detection.
  5. `scene` & `emit` — Canonical `.scene.json` (`v0.1.0`), structural `diff` engine, and stateless diagram emitters (D2, Mermaid, PlantUML, DOT) for external preview and rendering engines.

---

## Quick Start

### Prerequisites

- **Zig `0.17.0`** (see `.zigversion`)
- Optional: `libtree-sitter` (default `-Dtreesitter=true` links vendored grammars for all 6 non-Zig languages; `-Dtreesitter=false` builds without host `libtree-sitter.a`)

### Build & Test

```bash
zig build test
zig build
```

This produces `zig-out/bin/codemap` (native CLI).

### CLI Usage

```bash
# Scaffold a starter uml.toml
codemap init

# Generate Scene IR and UML diagrams (D2, Mermaid, PlantUML, DOT)
codemap gen --no-lsp -j 4

# Generate with Perfetto pipeline trace and cold cache
codemap gen --no-lsp --no-cache --trace=trace.json

# Verify architectural guardrails and CI diagram drift (human or JSON)
codemap check --fail-on-drift --no-lsp
codemap check --fail-on-drift --json --explain-drift --no-lsp

# Show structural diff between committed .scene.json and current codebase
codemap diff --no-lsp
codemap diff --json --no-lsp

# Explain dropped or filtered elements for a view
codemap explain <view_name>

# Inspect a symbol's containment path, members, and relationships
codemap inspect <symbol>
```

---

## Configuration (`uml.toml`)

```toml
[project]
name = "my-project"
root = "."
respect_gitignore = true

[extract]
mode = "hybrid"
lsp_timeout_ms = 5000

[views.core_domain_uml]
mode = "clustered"          # clustered | flat | c4-rollup | n-hop-slice | sequence
lod = "L2"                  # L0 | L1 | L2 | L3
include = ["src/**"]
visibility = "public"
aggregate_multi_edges = true

[guardrails]
forbid_cycles = true
deny = [
  "src/ir/** -> src/emit/**",
  "src/view/** -> src/extract/**",
]

[output]
dir = "docs/diagrams"
emit_scene_ir = true
adapters = ["d2", "mermaid"] # d2 | mermaid | plantuml | dot
```

*(Legacy view mode names `physical-clustered` and `pure-logical` remain accepted as aliases for `clustered` and `flat`.)*

---

## Exit Codes

| Code | Name | Meaning |
| :--- | :--- | :--- |
| `0` | `ok` | Pipeline, guardrails, and drift checks passed |
| `1` | `guardrail_fail` | `deny` rule violation or Tarjan SCC cycle detected |
| `2` | `drift_detected` | Committed `.scene.json` differs from generated Scene IR (`--fail-on-drift`) |
| `3` | `config_or_io` | Missing/invalid `uml.toml`, CLI usage error, or I/O failure |
| `4` | `strict_degraded` | `--strict` failed due to unresolved references or missing LSP servers |

---

## Documentation

- [`docs/README.md`](./docs/README.md) — Full index of architecture docs and formal pre-implementation specs (`docs/specs/`)
- [`CONTRIBUTING.md`](./CONTRIBUTING.md) — Development workflow, formatting, and determinism gates
- [`CHANGELOG.md`](./CHANGELOG.md) — Release history
- [`../architecture.jam`](../architecture.jam) — OpenPencil visual architecture board
