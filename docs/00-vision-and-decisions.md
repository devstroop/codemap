# codemap — Vision, Principles & Core Architecture Decisions

## 1. Problem Statement
Engineering teams rely on architecture diagrams to onboard developers, review changes, and guard module boundaries—yet both hand-drawn and automated diagram tools fail on real production codebases:

- **Diagram rot & zero code-to-diagram contract:** Hand-drawn diagrams drift out of date as soon as code ships, while generated diagrams rarely emit a stable, machine-verifiable contract (source hashes, line-independent symbol IDs, and structural diffs). Neither CI nor external tools can prove whether a diagram still matches live code.
- **Coupled truth and presentation:** Most tools tangle parsing, graph semantics, and visual layout into one brittle monolith. Teams are stuck with rigid auto-layouts instead of feeding verified structural truth into their own rendering, preview, or canvas tools.
- **Non-determinism breaks Git & CI:** Hash-map iteration order, parallel race conditions, timestamps, and host-specific paths produce noisy diffs on unchanged code, making architectural artifacts uncommittable and drift checks unreliable.
- **Polyglot & paradigm blind spots:** Single-language tools (`clang-uml`, `pyreverse`) cannot model polyglot repositories uniformly, and classical OOP class models distort modern constructs (Rust `struct` + split `impl` + `trait` + tagged `enum`, Go implicit interfaces, TypeScript structural types, Zig structs/unions).
- **Unfiltered spaghetti output:** Dumping every symbol and import produces unreadable hairballs with no declarative control over view scope, level of detail (`L0`–`L3`), visibility, or slice depth—and no way to explain why an element was included or hidden.
- **All-or-nothing analysis cost:** Tools that require a full compiler build or heavyweight language-server index break on incomplete branches and slow down CI, while regex-only scrapers miss cross-file imports and real type relationships.
- **Large refactors outpace line-by-line review:** When a PR touches dozens of files, raw text diffs hide accidental cross-layer coupling, circular dependencies, and drifting module boundaries. Teams need to review structural intent as a graph—not just a line diff—and enforce boundaries locally and in CI.

## 2. Product Vision
**codemap** (part of **devstroop**) is a fast, headless, deterministic polyglot codebase architecture compiler written in **Zig (`0.17.0`)**. It compiles any repository into a canonical single-plane structural graph (`nodes`, `members`, `edges`) governed by an executable architecture contract (`uml.toml`), powering living architecture diagrams, local and CI boundary enforcement, graph-level structural diffs, and machine-readable codebase context for external renderers and validators.

### Scope Boundaries
- **In Scope:** Hybrid extraction (Tree-sitter + on-demand LSP + optional SCIP), Canonical Semantic IR, declarative view projection and executable guardrails (`uml.toml`), deterministic structural diffs (`codemap diff`) and drift checks (`codemap check --fail-on-drift`), versioned **Diagram Scene IR (`v0.1.0`)**, and deterministic text emitters for **D2, PlantUML, Mermaid, and Graphviz DOT**.
- **Out of Scope (Non-Goals):** Built-in graph layout, SVG/Canvas rendering, and interactive browser preview servers. `codemap` intentionally delegates layout and visual rendering to external engines (D2, Mermaid, PlantUML, Graphviz, and IDE plugins).

## 3. Non-Negotiable Core Principles
1. **Bit-for-Bit Determinism:** Identical source commit + identical `uml.toml` = identical IR hash and output bytes across machines and operating systems.
2. **Language-Agnostic, Paradigm-Aware:** Never force non-OOP languages into broken OOP boxes; model a neutral Semantic IR and project through paradigm profiles.
3. **Hybrid Speed + Accuracy:** Fast zero-config Tree-sitter structural skeleton by default; targeted LSP queries only for unresolved references; optional SCIP ingest for massive monorepos.
4. **Unified Containment First:** Every container (workspace/package/dir/file/module) and declaration lives in a single-plane containment tree (`parent: NodeId`) with typed semantic `edges[]`, eliminating dual-hierarchy duplication.
5. **Developer-Owned Views & Guardrails:** Architecture views are declarative, versioned code (`uml.toml`) that double as CI boundary linters and drift detectors.

---

## 4. ADR-001: Core Engine Language — Zig vs. Rust

**Decision:** Adopt **Zig** (`0.17.0`, pinned via `.zigversion`) as the core engine language, using Data-Oriented Design (dense `u32` handle pools + per-stage `ArenaAllocator`).

### Why Zig Fits codemap Better Than Rust
| Dimension | Zig Advantage for codemap | Rust Trade-off |
| :--- | :--- | :--- |
| **C/C++ & Tree-sitter Gluing** | Tree-sitter grammars are C/C++ (`parser.c`, `scanner.c`/`cc`). `build.zig` + `zig cc`/`zig c++` + `@cImport` compile and statically link grammars cleanly with zero `bindgen`/build-script friction. | Cargo `build.rs` + `cc` crate + `bindgen` adds build complexity when bundling multiple C/C++ grammars. |
| **Graph Ergonomics** | Single-plane containment trees, cyclic symbol references, and Tarjan SCC / transitive reduction passes are effortless with `ArrayList` + `u32` handle arenas—no borrow-checker fighting. | Cyclic graphs and cross-referenced trees require index-wrapper boilerplate (`petgraph`, `slotmap`) or `Rc<RefCell<...>>`. |
| **Explicit Memory Lifetimes** | Compiler/indexer stages map 1:1 to `ArenaAllocator` lifetimes (Workspace → Parse → IR → View/Emit). Zero hidden allocations and predictable peak RSS. | Global allocator defaults hide intermediate allocations unless custom arenas (`bumpalo`) are threaded manually. |
| **Cross-Compilation** | Single-command cross-compilation for macOS, Linux, and Windows static binaries out of the box. | Requires `rustup target` management and C cross-linker configuration (`zigbuild` is often used anyway). |
| **Control Flow & Build Speed** | Straightforward imperative control flow and fast incremental compiles keep iteration tight on graph algorithms. | Slower compile times with large proc-macro dependency trees (`serde`, `tokio`, `prost`). |

### Known Zig Trade-offs & Mitigations
- **Pre-1.0 stdlib churn:** Pin an exact Zig compiler version (`.zigversion`) and isolate OS/IO/JSON/Process primitives behind a thin internal `src/sys/` shim so upgrades touch one folder.
- **Smaller package ecosystem (LSP, TOML, SCIP Protobuf, `.gitignore`):**
  - *LSP JSON-RPC 2.0:* Small, well-specified protocol (`Content-Length` framing + JSON); owning a lean, pipelined client avoids async-runtime bloat and guarantees deterministic merge order.
  - *`uml.toml` parser:* Owning a focused TOML parser keeps zero external dependencies and gives crisp config diagnostics.
  - *SCIP Protobuf:* Wrap `upb`/`nanopb` via `@cImport` or a minimal generated wire decoder when Tier 3 ingest is enabled.
- **Ordered Maps:** Zig's `std.ArrayHashMap` is insertion-ordered rather than tree-ordered like Rust's `BTreeMap`. Determinism is enforced via explicit canonical sorting passes (`std.mem.sort`) before IR freeze and emission—which is also faster and more cache-friendly for batch pipelines.
