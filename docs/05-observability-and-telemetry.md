# 05 — Observability, Telemetry & Architectural Intelligence

`codemap`'s observability is split into **two orthogonal planes**—Engine Introspection and Codebase Architectural Intelligence—separated from the canonical pipeline by a strict **Determinism Firewall**.

## 1. The Determinism Firewall (Out-of-Band Invariant)
- **Canonical Deterministic Path:** `Workspace + uml.toml → Hybrid Extract → Semantic IR (SoA) → View Projector → Diagram Scene IR + External Emitters`. Contains **zero** wall-clock timestamps, absolute host paths, thread IDs, or telemetry counters.
- **Out-of-Band Event Bus (Read-Only Taps):** Instrumentation hooks write strictly to side-channel sinks (`stderr`, `--json`, `--trace=<path>`, or `.codemap/telemetry/`). *(Planned sinks: `--sarif`, `--trace-lsp`.)*

---

## 2. Plane A — Engine Observability (Introspecting codemap)
Designed so developers and maintainers never treat the mapper as a black box:

1. **Resolution & Confidence Telemetry:**
   - Per-language and per-view breakdown: `% Exact (LSP)` vs `% Exact (SCIP)` vs `% Syntactic Heuristic` vs `% Unresolved`.
   - Root-cause counters for unresolved refs: missing LSP binary, per-request timeout, syntax error recovery, or unsupported macro expansion.
2. **Filter Provenance (`codemap explain <view>` / `--why-hidden`):**
   - Records a lightweight `DropRecord` whenever Stage 04 filters or folds an entity or edge:
     - `excluded_by_glob`, `below_visibility_threshold`, `exceeded_max_hops`, `removed_by_transitive_reduction`, `collapsed_into_external_stub`.
   - Points directly to the exact `uml.toml` view rule responsible.
3. **Semantic Drift Diff (`codemap check --explain-drift`):**
   - Never fails CI with an opaque hash mismatch alone.
   - Separates `config_hash` drift vs `schema_version` drift vs `content_hash` drift, and prints exact added/removed entities, signature changes, and newly introduced edges.
4. **Perfetto Pipeline Tracing:**
   - `--trace=<path>` (shipped in `v0.1.0`) emits **Chrome TraceEvent JSON** (opens offline in Perfetto UI) with monotonic stage spans across the compiler pipeline.
   - *Roadmap / Deferred:* per-arena peak RSS counters and `--trace-lsp lsp.jsonl` raw JSON-RPC wire taps.

---

## 3. Plane B — Codebase Observability (Architectural Intelligence)
Computed directly from the frozen single-plane Semantic IR:

1. **Coupling & Stability Metrics (Per Module / Folder / Type):**
   - **Afferent Coupling ($C_a$):** External modules depending on this module.
   - **Efferent Coupling ($C_e$):** External modules this module depends on.
   - **Instability ($I = C_e / (C_a + C_e)$):** `0.0` (maximally stable) to `1.0` (maximally unstable).
   - **Abstractness ($A = T_a / (T_a + T_c)$):** Ratio of contracts/traits/abstract types to concrete types, flagging **Zone of Pain** (rigid concrete hubs) and **Zone of Uselessness** (unused abstractions).
2. **Tarjan SCC Cycles & Boundary Leaks:**
   - Runs Tarjan's Strongly Connected Components on physical folder and logical module graphs to isolate minimal circular dependency rings.
   - Flags forbidden `deny` layer crossings and private/internal types leaking through public API signatures.
3. **Structural Diff (`codemap diff main..HEAD`):**
   - Deterministically compares two Scene IR snapshots to report newly coupled modules, public API surface churn, net cycle count delta, and complexity growth.

---

## 4. Standard Output Formats & Integration Sinks
| Sink | Format | Status | Purpose |
| :--- | :--- | :--- | :--- |
| **Developer Terminal / CI** | `stderr` + `--json` | **Shipped (`v0.1.0`)** | Coverage stats, `explain` drop provenance, `check --json`, `diff --json` |
| **Perfetto UI (Offline)** | **TraceEvent JSON** (`--trace`) | **Shipped (`v0.1.0`)** | Monotonic pipeline stage timeline flamegraphs |
| **CI & IDE Diagnostics** | **SARIF 2.1.0** | *Roadmap* | GitHub Code Scanning & IDE Problems (`file:line:col`) |
| **PR Review Bot** | **Markdown + Metrics JSON** | *Roadmap* | Automated PR delta table ($C_a/C_e/I$, new cross-layer edges, cycles) |
