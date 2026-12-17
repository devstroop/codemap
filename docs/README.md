# codemap Documentation Index

Architecture and specification docs for **codemap** (a **devstroop** project) — a fast, deterministic polyglot codebase architecture mapper written in **Zig (`0.17.0`)**.

`codemap` is a headless, deterministic code-to-UML compiler and verifier. It parses repositories into a canonical single-plane **Semantic IR**, enforces architectural guardrails and CI drift checks, and emits versioned **Scene IR (`v0.1.0`)** alongside external diagram formats (**D2**, **Mermaid**, **PlantUML**, **Graphviz DOT**) so external rendering and preview engines can render, validate, and trace diagrams back to exact source code. Layout and visual rendering are permanently out of scope.

## Architecture Docs (`docs/`)
1. [`00-vision-and-decisions.md`](./00-vision-and-decisions.md) — Product vision, core principles, scope boundaries, and **ADR-001 (Zig vs. Rust)**.
2. [`01-system-architecture.md`](./01-system-architecture.md) — Headless compiler boundary, 5-stage deterministic pipeline, Tier 1.5 import/scope resolution, core language priority, and arena memory lifecycle.
3. [`01b-data-flow-diagrams.md`](./01b-data-flow-diagrams.md) — Formal Mermaid Data Flow Diagrams (Level 0 System Context, Level 1 Pipeline & Data Stores, Level 2A Extraction & Resolution, Level 2B External Engine Validation & Code-Matching Loop).
4. [`02-semantic-ir-and-paradigms.md`](./02-semantic-ir-and-paradigms.md) — Data-oriented single-plane SoA IR (`nodes`, `members`, `edges`), paradigm translation matrix, and 4-layer determinism contract.
5. [`03-hybrid-extraction-and-config.md`](./03-hybrid-extraction-and-config.md) — Tier 1 Tree-sitter + Tier 1.5 Offline Import/Scope Resolver + Tier 2 Selective LSP (`didOpen` + multi-method RPCs), deferred Tier 3 SCIP/`libclang`, `uml.toml`, guardrails, and CLI surface.
6. [`04-scene-ir-and-emitters.md`](./04-scene-ir-and-emitters.md) — Bidirectional code-matching **Scene IR (`v0.1.x`)** contract (`sources` hashes, full `source_ref` spans, line-independent BLAKE3 IDs) and external adapter emitters (D2, PlantUML, Mermaid, DOT).
7. [`05-observability-and-telemetry.md`](./05-observability-and-telemetry.md) — Determinism Firewall, Plane A (Engine Observability), Plane B (Codebase Architectural Intelligence), and output sinks.
8. [`06-build-cache-and-testing.md`](./06-build-cache-and-testing.md) — Zig `build.zig` topology, 3-level content-addressed `.codemap/cache/`, and determinism verification harness.
9. [`07-end-to-end-polyglot-trace.md`](./07-end-to-end-polyglot-trace.md) — Worked trace of a Rust + Go + TypeScript workspace across every pipeline boundary.
10. [`08-language-plugin-contract.md`](./08-language-plugin-contract.md) — 5-step onboarding contract for adding a new language via vendored Tree-sitter grammars, direct walkers, paradigm profiles, and LSP capability maps.
11. [`09-sample-inputs-and-expected-outputs.md`](./09-sample-inputs-and-expected-outputs.md) — Golden reference inputs (`uml.toml` + Rust/Go sources) and expected Scene IR, D2, `explain`, and CI drift/guardrail outputs.
12. [`10-module-map-cli-and-sequence.md`](./10-module-map-cli-and-sequence.md) — Complete `src/` module map, self-hosted layering rules, CLI specification (`init`, `gen`, `check`, `diff`, `inspect`, `explain`), and sequence mode.
13. [`11-concurrency-exit-codes-and-nfr.md`](./11-concurrency-exit-codes-and-nfr.md) — Lock-free `-j N` extraction, concurrent LSP multiplexer, CI exit codes (`0`–`4`), NFR budgets, and workspace hygiene.

## Formal Specs (`docs/specs/`)
1. [`specs/01-formal-schemas.md`](./specs/01-formal-schemas.md) — Normative `uml.toml`, Scene IR (`v0.1.0` JSON Schema), and `explain`/`inspect` schemas.
2. [`specs/02-ir-and-module-contracts.md`](./specs/02-ir-and-module-contracts.md) — Arena ownership, dense `u32` SoA Semantic IR pools, `UnresolvedRef`/`LspPatch`, `.scm` capture contract, and `src/sys/` boundary.
3. [`specs/03-milestone-and-acceptance-plan.md`](./specs/03-milestone-and-acceptance-plan.md) — Phased implementation milestones and quantitative acceptance gates.
