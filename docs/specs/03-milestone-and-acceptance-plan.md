# Spec 03 — Phased Milestone & Acceptance-Gate Plan

This plan sequences implementation from deterministic core → hybrid extraction, guardrails, observability, and external diagram emitters, with explicit quantitative pass gates at every milestone.

---

## Milestone 0 — Repository & Determinism Harness Bootstrap
- **Scope:**
  - Pin Zig version in `.zigversion` (`0.17.0`); scaffold `build.zig` with optional `libtree-sitter` and `BLAKE3`.
  - Implement `src/sys/` shims (`fs`, `proc`, `poll`, `hash`, `json`) and `tests/fixtures/` skeleton.
- **Exit Gate:**
  - `zig build test` passes on `macos-arm64`, `linux-x86_64`, and `windows-x86_64` with zero leaks under `std.testing.allocator`.

---

## Milestone 1 — Syntax Skeleton, Canonical IR & External Emitters
- **Scope:**
  - `src/config/` (`uml.toml` parser + validator + `config_hash`, `codemap init`).
  - `src/workspace/` (deterministic walker + `.gitignore` + L1 cache).
  - `src/extract/` (Tier 1 worker pool `-j N` + per-file `parse_scratch_arena` + initial languages: Zig, Rust, Go, TypeScript).
  - `src/ir/` (SoA pools + Rust/Go/TS paradigm mappers + `std.mem.sort` freeze).
  - `src/scene/` + `src/emit/` (Scene IR `v0.1.0` + D2, Mermaid, PlantUML, and Graphviz DOT emitters).
- **Exit Gate:**
  - Tier 1 cold throughput `< 500 ms / 10k files`, warm `< 80 ms`, peak RSS `< 150 MB @ 50k LOC`.
  - Golden `.scene.json` and `.d2`/`.mmd` snapshots pass for Zig, Rust, Go, and TypeScript fixtures.

---

## Milestone 2 — Hybrid LSP/SCIP, View Engine, Guardrails & Observability
- **Scope:**
  - `src/extract/lsp_client.zig` (pipelined `N=32` JSON-RPC 2.0 multiplexer + `5000 ms` circuit breaker + `--strict` exit `4`).
  - Optional Tier 3 `.scip` index ingest + L2/L3 cache.
  - `src/view/` (`clustered`, `flat`, `c4-rollup`, `n-hop-slice`, `sequence`, `L0`–`L3` LOD, Spaghetti Killer + `DropRecord` provenance).
  - `src/guardrail/` (`deny`/`allow` globs, Tarjan SCC cycles, `--fail-on-drift` exit `2`).
  - `src/telemetry/` (Determinism Firewall, `codemap explain`, `codemap inspect`, `--explain-drift`, Perfetto TraceEvent JSON).
  - Full 7-language support: Zig, Rust, Go, TypeScript, Python, Java, and C/C++.
- **Exit Gate (Release Gate):**
  1. **100× Chaos Determinism Gate:** 100 consecutive runs with randomized walk orders, `-j1`/`-j4`/`-j16`, and jittered LSP latencies produce **0 byte diff** vs `--no-cache`.
  2. **7-Language Golden Suite:** All 7 language fixtures pass exact `.scene.json` + external emitter snapshots.
  3. **CI Contract:** Exit codes `0`–`4` verified, self-hosted `[guardrails]` pass on `codemap`'s own `src/` tree, and cross-OS Scene IR bytes match identically across macOS, Linux, and Windows.
