# 10 — Module Map, CLI Specification & Sequence Diagrams

## 1. Complete `src/` Module Map & Dependency Boundaries
Every subsystem in `src/` has a single responsibility, strict downward dependency direction (enforced by `[guardrails]` in `uml.toml` on `codemap`'s own repo), and explicit arena ownership:

```text
codemap/
├── build.zig                    # Zig build graph: native CLI, core module, optional libtree-sitter
├── build.zig.zon                # Package manifest & fingerprint
├── .zigversion                  # Pinned Zig compiler version (0.17.0)
├── src/
│   ├── main.zig                 # CLI entrypoint, arg parsing, exit code mapping (0..4)
│   ├── root.zig                 # Core library entrypoint & integration tests
│   ├── sys/                     # Thin OS, IO, process, poll, JSON, and BLAKE3 shims
│   │   ├── root.zig
│   │   ├── fs.zig
│   │   ├── hash.zig
│   │   ├── json.zig
│   │   ├── poll.zig
│   │   └── proc.zig
│   ├── config/root.zig          # uml.toml parser, schema validator, config_hash (BLAKE3)
│   ├── workspace/
│   │   ├── root.zig             # Deterministic lexicographical walker & .gitignore matcher
│   │   └── cache.zig            # L1-L3 content-addressed .codemap/cache/ with atomic writes
│   ├── extract/
│   │   ├── root.zig             # Parallel Tier 1 extractor (-j N), Tier 1.5 offline resolver & dispatch
│   │   ├── treesitter.zig       # Direct @cImport libtree-sitter C walkers (with -Dtreesitter=false fallback)
│   │   ├── l1_cache.zig         # Content-addressed L1 extraction binary cache (CML1)
│   │   ├── lsp.zig              # Language server profiles & capability map
│   │   └── lsp_client.zig       # Pipelined JSON-RPC 2.0 client, L2 cache (CML2) & circuit breaker
│   ├── ir/root.zig              # Single-plane SoA SemanticGraph (nodes/members/edges), BLAKE3 IDs, freeze()
│   ├── view/root.zig            # 5 projection modes, L0-L3 LOD, DropRecord provenance
│   ├── guardrail/root.zig       # Glob deny/allow evaluator, Tarjan SCC cycle detector, CI drift checker
│   ├── telemetry/root.zig       # Out-of-band diagnostics, resolution stats, Perfetto TraceEvent JSON
│   ├── scene/
│   │   ├── root.zig             # Versioned Diagram Scene IR (v0.1.0) types & canonical serializer
│   │   └── diff.zig             # Structural Scene IR diff engine (nodes/edges/sources drift)
│   └── emit/root.zig            # External diagram emitters: D2, Mermaid, PlantUML, Graphviz DOT
└── tests/
    └── fixtures/                # 7-language golden repositories & determinism suite
```

### Hard Layering Rules (Self-Hosted `[guardrails]`)
- `src/ir/` MUST NOT import `src/view/` or `src/emit/`.
- `src/view/` MUST NOT import `src/extract/` or `src/emit/`.
- `src/telemetry/` MUST NOT mutate any IR or Scene IR state (**Determinism Firewall**).
- OS/process/filesystem calls route through `src/sys/` to insulate pre-1.0 Zig stdlib churn.

---

## 2. Full CLI Specification
All commands emit deterministic outputs to `stdout` / configured files and out-of-band diagnostics to `stderr` or `.codemap/telemetry/`.

| Command | Primary Purpose | Key Flags |
| :--- | :--- | :--- |
| `codemap init` | Scaffold a starter `uml.toml` in the current workspace | `--force`, `--root <path>` |
| `codemap gen` | Run the 5-stage pipeline and emit `.scene.json` + configured adapter outputs | `--view <name>`, `--no-lsp`, `--no-cache`, `--strict`, `-j <N>`, `--trace=<path>` |
| `codemap check` | Verify CI architectural `[guardrails]` (`deny`, Tarjan SCC) and artifact drift | `--fail-on-drift`, `--explain-drift`, `--json`, `--strict`, `--no-lsp`, `-j <N>` |
| `codemap diff` | Report structural drift between committed `.scene.json` baselines and live source | `--json`, `--no-lsp`, `-j <N>` |
| `codemap inspect <symbol>` | Dump containment parent, relative path, stereotypes, members, and incoming/outgoing edges | `--json`, `--no-lsp` |
| `codemap explain <view>` | Query `DropRecord` provenance (why an entity/edge was hidden, folded, or reduced) | `--symbol <id>`, `--json`, `--no-lsp` |

---

## 3. Sequence / Lifeline Diagram Mode (`mode = "sequence"`)
In addition to structural class/component/C4 views, `codemap` supports deterministic **Sequence / Lifeline Diagrams** driven by `callHierarchy/outgoingCalls` (Tier 2 LSP) or Tier 3 SCIP call occurrences:

- **View Configuration (`uml.toml`):**
  - `mode = "sequence"`
  - `entry_symbols = ["..."]` — ordered list of starting callables (lifeline roots).
  - `max_hops = <N>` — bounded call-depth traversal to prevent trace explosion.
- **Scene IR Representation:**
  - `nodes[]` represent ordered **Lifelines** (sorted deterministically by first-activation order, tie-broken by canonical `EntityId`).
  - `edges[]` carry monotonic sequence indices (`seq: 1, 2, ...`), call kind (`sync`, `async`, `return`, `self_call`), and resolution provenance (`exact_lsp`, `scip`, `syntactic_heuristic`).
- **External Emitter Output:**
  - Emits native `sequenceDiagram` (Mermaid), `@startuml` lifelines (PlantUML), or `shape: sequence_diagram` (D2) for external rendering.
