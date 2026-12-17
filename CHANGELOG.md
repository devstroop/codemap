# Changelog

All notable changes to **codemap** are documented in this file.

## [0.1.0] - 2026-12-17

### Added
- **Phase 0 & Platform Layer (`src/sys/`, `build.zig`)**:
  - Zig `0.17.0` native CLI build target with `-Dtreesitter=true` (default) and `-Dtreesitter=false` build options.
  - `BLAKE3` tagged hashing, deterministic JSON escaping, workspace-relative POSIX path normalization, and process/poll wrappers.
- **Core Code-to-UML Pipeline**:
  - `uml.toml` parser with multi-line array support, comment stripping, validation, and canonical `config_hash`.
  - Pruned lexicographical workspace walker (skipping VCS, build, cache, and gitignored directories before `openDir`) and L1–L3 content-addressed `.codemap/cache/` (`CML1` extraction cache, `CML2` per-file LSP response cache, and L3 Scene IR cache) with atomic writes and `--no-cache` bypass.
  - Single-plane arena-backed Structure-of-Arrays `SemanticGraph` (`StringPool`, `nodes`, `members`, `edges`) with paradigm merging and canonical `freeze()`.
  - 7-language Tier 1 extractors (`zig`, `rust`, `go`, `typescript`, `python`, `java`, `cpp`) using native `std.zig.Ast` for Zig and bundled Tree-sitter C grammars (`vendor/grammars/`) for all 6 non-Zig languages, lock-free `-j N` parallel extraction pool, Tier 1.5 offline cross-file import resolution across all 7 languages, and live JSON-RPC 2.0 stdio Tier 2 LSP multiplexer (`gen`, `check`, `diff`).
  - View projection (`clustered`, `flat`, `c4-rollup`, `n-hop-slice`, `sequence`, with backward-compatible `physical-clustered` and `pure-logical` aliases) with `L0`–`L3` LOD and `DropRecord` provenance.
  - Architectural guardrails (`deny`/`allow` globs, Tarjan SCC cycle detection, `--fail-on-drift`, `--explain-drift`), structural `codemap diff` and `--json` drift output for external validators, $C_a/C_e/I$ coupling telemetry, and Perfetto `trace.json` (`--trace`).
  - Canonical `SceneIR` (`v0.1.0`) serializer and stateless D2, Mermaid, PlantUML, and DOT emitters for external rendering engines.
- **Verification & Self-Hosting**:
  - 7-language golden fixture test suite, 5-language Tier 1.5 cross-file import resolution tests, end-to-end Tier 2 LSP + L2 cache subprocess integration test, 100x permuted-order chaos determinism gate, `-j 1` vs `-j 4` parallel determinism test, and self-hosted `uml.toml` dogfooding.

### Removed
- **Built-In Rendering & Preview Engine**: Removed built-in layout/SVG/WASM rendering (`src/render/`), `uml.layout.lock`, and `codemap serve` to keep `codemap` focused strictly on deterministic headless code-to-UML compilation for external rendering and validation engines.
