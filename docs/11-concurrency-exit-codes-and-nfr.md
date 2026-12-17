# 11 — Concurrency, Exit Codes, NFR Budgets & Workspace Hygiene

## 1. Lock-Free Concurrency & Determinism Barrier
`codemap` parallelizes I/O and parsing aggressively while guaranteeing **zero race conditions and bit-identical outputs** across any thread count (`-j 1` vs `-j 16`):

1. **Pre-Indexed Worker Pool (`-j N`, Tier 1 Extraction):**
   - Stage 01 assigns every discovered file a dense, lexicographically ordered `file_id: u32`.
   - Worker threads pull `file_id` jobs from a lock-free atomic counter, parse inside a thread-local `parse_scratch_arena` (reset after each file), and write exclusively to their pre-allocated slot `results[file_id]`.
   - No shared mutable AST or symbol tables exist across workers.
2. **Concurrent LSP Multiplexer (Tier 2):**
   - Spawns at most **1 LSP process per `(LanguageId, WorkspaceRoot)`** pair.
   - Multiplexes up to **`N = 32` pipelined JSON-RPC 2.0 requests** in flight over stdio using OS-native event readiness (`poll` / `epoll` / `kqueue` abstracted in `src/sys/`).
   - Responses are written into pre-indexed `patches[req_id]` slots, bounded by a **`5000 ms` per-server circuit breaker**.
3. **Single-Thread Canonical Barrier & Freeze:**
   - Once Tier 1 and Tier 2 complete, a single deterministic thread merges `results[0..F]` and `patches[0..R]` into `ir_arena`.
   - Assigns `BLAKE3` Canonical Symbol IDs, executes `std.mem.sort` across all single-plane SoA pools (`nodes`, `members`, `edges`), and **freezes `ir_arena` as read-only** before Stage 04 (`view/` + `guardrail/`) begins.

---

## 2. CI Exit Code Contract (`0`–`4`)
Exit codes are explicit and machine-actionable so CI pipelines can distinguish architectural violations from drift or tooling degradation:

| Code | Constant | Trigger Condition |
| :---: | :--- | :--- |
| **`0`** | `EXIT_OK` | Generation, guardrail checks, and drift verification succeeded cleanly. |
| **`1`** | `EXIT_GUARDRAIL_FAIL` | One or more `[guardrails]` `deny` rules violated or Tarjan SCC circular dependency detected. |
| **`2`** | `EXIT_DRIFT_DETECTED` | Under `--fail-on-drift`, committed `.scene.json` differs from current source/config. |
| **`3`** | `EXIT_CONFIG_OR_IO` | Invalid `uml.toml` schema, missing workspace root, unreadable file, or incompatible `schema_version`. |
| **`4`** | `EXIT_STRICT_DEGRADED` | Under `--strict`, an LSP server was missing/timed out or `UnresolvedRef` records remained unresolved. |

---

## 3. Non-Functional Requirements (NFR Budgets)
Measurable performance and resource ceilings enforced in CI benchmarks:

- **Tier 1 Extraction Throughput:** `< 500 ms` cold / `< 80 ms` warm per **10,000 files** (Tree-sitter skeleton + L1 cache).
- **Peak Memory Ceiling:** `< 150 MB` RSS at **50,000 LOC** (enforced via per-file `parse_scratch_arena` reset and per-view `view_arena` teardown).
- **LSP Circuit Breaker:** `5000 ms` hard cap per language server session; degrades gracefully to syntactic heuristics unless `--strict` is set.

---

## 4. Schema Versioning & Workspace Hygiene
- **`schema_version` Semver Contract:**
  - **Patch bumps (`0.1.0` → `0.1.x`)** are strictly additive and backwards-compatible; unknown optional fields are ignored cleanly.
  - **Major bumps** (e.g., `0.x.0` → `1.0.0`) fail fast with `EXIT_CONFIG_OR_IO` (`3`) and print an explicit migration hint.
- **Git-Committed vs. Gitignored Artifacts:**
  - **Commit to Git:** `uml.toml` and `docs/diagrams/*.scene.json` (plus emitted `.d2` / `.mmd` / `.puml` / `.dot` outputs).
  - **Gitignore:** `.codemap/cache/` and `.codemap/telemetry/` (local speedups and Perfetto/diagnostic traces).
- **Path & Host Isolation:**
  - Zero absolute host filesystem paths (`/Users/...`, `C:\...`, `/home/...`) may appear in `.scene.json` or emitted diagrams—all `source_ref.path` values are normalized workspace-relative POSIX paths.
