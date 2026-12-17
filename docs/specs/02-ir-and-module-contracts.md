# Spec 02 — Semantic IR, Arena & Module Boundary Contracts

*(Specification-level type contracts and invariants.)*

---

## 1. Arena Ownership & Lifecycle Contract
Every pipeline stage receives read-only slices from prior stages and allocates strictly within its designated arena:

| Arena | Lifetime | Owner Stage | Permitted Allocations |
| :--- | :--- | :--- | :--- |
| `workspace_arena` | Full CLI invocation | Stage 01 (`config`, `workspace`) | `StringPool` (interned paths/names), parsed `uml.toml`, `FileEntry[]` |
| `parse_scratch_arena` | Per-file (worker thread-local) | Stage 02 (`extract`) | Tree-sitter `TSTree` wrappers, temporary AST captures, per-file symbol tables |
| `ir_arena` | Stage 03 → Process Exit | Stage 03 (`ir`) | Frozen single-plane SoA pools (`nodes`, `members`, `edges`), `StringPool`, `node_index` (`BLAKE3` ID map) |
| `view_arena` | Per `[views.<name>]` | Stage 04–05 (`view`, `scene`, `emit`) | Projected `SceneIR`, `DropRecord[]`, adapter output buffers |

**Invariant:** `parse_scratch_arena.reset(.retain_capacity)` MUST run after every file in Tier 1 so peak RSS remains `< 150 MB @ 50k LOC`.

---

## 2. Dense `u32` SoA Semantic IR Contract (`src/ir/`)

All cross-references use dense `u32` indices (`NULL_IDX = std.math.maxInt(u32)`), eliminating pointer chasing and enabling compact, cache-friendly traversal.

### 2.1 `StringPool`
- Deduplicated UTF-8 byte buffer + `StringId = u32` (byte offset + length slice).
- Interned strings are immutable once Stage 03 freezes `ir_arena`.

### 2.2 `nodes[]` (Unified Containment & Declaration Pool)
- `canonical_id`: `[32]u8` (`BLAKE3("node:" || fqn || kind)`)
- `kind`: `enum { workspace, package, directory, file, module, namespace, class, struct, interface, trait, enum_sum, function, type_alias, external_stub }`
- `parent`: `NodeId` (`u32`, `NULL_IDX` for workspace root)
- `visibility`: `enum { public, package, private }`
- `name`: `StringId`, `fqn`: `StringId`, `rel_path`: `StringId` (normalized POSIX relative path, never absolute host path)
- `content_hash`: `[32]u8` (`BLAKE3` of file bytes; zeroed for non-files)
- `stereotype`: `StringId` (e.g., `"sum-type"`, `"trait"`, `"interface"`)
- `primary_span`: `SourceSpan { file_node: NodeId, line: u32, col: u32, end_line: u32, end_col: u32 }`
- `member_start`, `member_len`: `u32` range into `members[]`

### 2.3 `members[]` (Fields, Methods, Enum Variants)
- `owner`: `NodeId`
- `kind`: `enum { field, method, variant, associated_type, export }`
- `visibility`: `enum { public, package, private }`
- `name`: `StringId`
- `signature`: `StringId` (normalized display signature)
- `type_ref`: `NodeId` (`NULL_IDX` if primitive or unresolved)

### 2.4 `edges[]` (Typed Relationships)
- `canonical_id`: `[32]u8` (`BLAKE3("edge:" || from_id || to_id || kind || label)`)
- `from`: `NodeId`
- `to`: `NodeId`
- `kind`: `enum { inherits, implements, composes, aggregates, associates, depends_on, calls }`
- `label`: `StringId` (field name or call site)
- `resolution`: `enum { exact_lsp, scip, import_resolved, syntactic_heuristic, unresolved }`
- `source_span`: `SourceSpan { file_node: NodeId, line: u32, col: u32, end_line: u32, end_col: u32 }`

### Canonical Freeze Contract
Before Stage 03 exits:
1. Sort `nodes[]` lexicographically by `canonical_id` (remapping `NodeId` indices across `parent`, `primary_span.file_node`, `members[].owner`, `members[].type_ref`, and `edges[]`).
2. Sort `members[]` by `(owner, kind, name, signature)` and recompute `member_start`/`member_len`.
3. Sort `edges[]` by `(from, to, kind, label, source_span)`.
4. Mark `frozen = true` (read-only).

---

## 3. Hybrid Extraction Contracts (`src/extract/`)

### 3.1 Tier 1 Language Extractor Contract (`src/extract/`)
Every supported language (`zig`, `rust`, `go`, `typescript`, `python`, `java`, `cpp`) implements:
- `LanguageId` & file extensions in `src/workspace/root.zig`
- Vendored Tree-sitter C grammar under `vendor/grammars/<lang>/src/` wired into `build.zig` (Zig itself uses native `std.zig.Ast`)
- Direct Tree-sitter AST walker in `src/extract/treesitter.zig` + pure-Zig fallback in `src/extract/root.zig` (for `-Dtreesitter=false`)
- Tier 1.5 offline import/include resolver in `src/extract/root.zig`
- Default LSP server command & capability profile in `src/extract/lsp.zig`

### 3.2 `UnresolvedRef` & `LspPatch`
- **`UnresolvedRef`:** `{ req_id: u32, file_node: NodeId, line: u32, col: u32, expected_kind: RefKind, raw_name: StringId }`
- **`LspPatch`:** `{ req_id: u32, status: enum { resolved, not_found, timeout, server_missing }, target_file: StringId, target_line: u32, target_col: u32, resolved_kind: EdgeKind }`
- **Merge Rule:** Worker threads write `UnresolvedRef[]` per `file_id`; LSP multiplexer writes `LspPatch[req_id]`. The single-thread barrier applies patches in ascending `req_id` order.

---

## 4. `src/sys/` Platform Abstraction Boundary
To insulate `codemap` from pre-1.0 Zig `std` API churn across macOS, Linux, and Windows:
- `sys.fs`: `readFileAlloc`, `writeFileAtomic` (temp file + rename), `walkDirDeterministic`
- `sys.proc`: `spawnStdio`, `killWithTimeout`
- `sys.poll`: `pollFds` (`kqueue` / `epoll` / `poll` wrapper for `N=32` LSP multiplexing)
- `sys.hash`: `blake3` (streaming + one-shot 32-byte digest)
- `sys.json`: `parseStrict`, `stringifyCanonical` (sorted keys, LF)
