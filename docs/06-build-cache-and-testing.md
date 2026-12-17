# 06 — Zig Build Graph, Incremental Cache & Determinism Verification Harness

## 1. Zig `build.zig` Dependency & Target Topology
`codemap` compiles as a **single zero-dependency native static binary** (`zig-out/bin/codemap`) with no external CMake, `pkg-config`, or Cargo build-script chains.

- **Toolchain Pinning & Isolation:**
  - Pin exact compiler version in `.zigversion` (`0.17.0`).
  - Isolate OS, IO, process spawning, polling, hashing, and JSON primitives inside `src/sys/` so pre-1.0 Zig stdlib upgrades touch one directory.
- **Static C Gluing (`zig cc` + `@cImport`):**
  - Links `libtree-sitter` runtime + vendored C grammars (`vendor/grammars/` for `rust`, `go`, `typescript`, `python`, `java`, `cpp`; native `std.zig.Ast` for `zig`), with `-Dtreesitter=false` supported for pure-Zig fallback builds.
  - *Deferred:* Optional `libclang`/LLVM C bindings (macro-heavy C/C++ repos) and `upb`/`nanopb` (Tier 3 `.scip` protobuf decoding).
- **Compilation Target:**
  - `codemap` — Native CLI binary (`macos-arm64`, `linux-x86_64`, `linux-aarch64`, `windows-x86_64`).

---

## 2. Three-Level Content-Addressed Cache (`.codemap/cache/`)
Caching is strictly a pure speedup optimization; deleting `.codemap/cache/` must never change a single byte of output.

| Level | Cache Key (BLAKE3) | Cached Artifact | Invalidation Trigger |
| :--- | :--- | :--- | :--- |
| **L1 — File Extract** | `BLAKE3(file_bytes \|\| grammar_ver \|\| engine_ver)` | Tier 1 AST skeleton + `UnresolvedRef[]` | File edit, grammar update, or engine bump |
| **L2 — Semantic Resolution** | `BLAKE3(file_hash \|\| dep_closure_hash \|\| lsp_server_ver)` | Resolved LSP/SCIP target bindings for file | Edit in file or any transitive dependency, or LSP upgrade |
| **L3 — View & Scene** | `BLAKE3(ir_hash \|\| view_config_hash \|\| schema_ver)` | Projected `.scene.json` + emitted diagram bytes | IR change, `uml.toml` view change, or schema bump |

- **Atomic Writes:** All cache entries are written to temp files and atomically renamed to prevent corruption on `Ctrl-C`.
- **Golden Cache Invariant:** Warm-cache runs MUST produce bit-for-bit identical bytes to `codemap gen --no-cache` (enforced in CI).

---

## 3. Four-Layer Determinism & Correctness Verification Harness
Every PR and release is gated by four escalating test layers:

1. **Layer 1 — Unit, Property & Leak Tests (`zig build test`):**
   - Canonical Symbol ID stability and `std.mem.sort` total-ordering invariance under shuffled inputs.
   - Tarjan SCC cycle detection, transitive reduction, and glob `deny`-rule edge cases.
   - `std.testing.allocator` enforces zero memory leaks across all 4 arenas.
2. **Layer 2 — Polyglot Golden Fixture Suite (`tests/fixtures/`):**
   - Curated mini-repositories for **Zig, Rust, TypeScript, Go, Python, Java, and C++**.
   - Explicitly exercises tricky constructs: Rust `struct` + split `impl` blocks across files, Go implicit interface satisfaction, TypeScript barrel re-exports, circular module rings, and broken syntax error recovery.
   - Asserts exact `.scene.json` and external emitter (D2, Mermaid, PlantUML, DOT) golden snapshots.
3. **Layer 3 — 100× Permuted-Order Chaos Determinism Gate:**
   - Runs `codemap gen` **100 consecutive times** with randomized file-walk orders, varying worker thread counts (`-j1`, `-j4`, `-j16`), and mocked jittered LSP response latencies.
   - Compares warm cache vs `--no-cache` and asserts **zero byte diff** on `content_hash` and all generated outputs.
4. **Layer 4 — Cross-OS Byte-Identity CI:**
   - Executes on `macos-arm64`, `linux-x86_64`, and `windows-x86_64` asserting identical `.scene.json` and emitted diagram bytes across platforms.
