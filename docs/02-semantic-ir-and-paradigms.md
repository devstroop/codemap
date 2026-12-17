# 02 — Canonical Semantic IR & Paradigm Profiles

The **Canonical Semantic IR** is the heart of `codemap`. It decouples language-specific parsing from view projection, guardrails, and output emission so that adding a new language only requires an extractor and paradigm mapping—never touching views, guardrails, or emitters.

## 1. Data-Oriented Graph Representation
All containers, declarations, members, and edges are stored in flat, contiguous arrays (handle pools) indexed by dense `u32` handles (`NodeId`, `MemberId`, `EdgeId`, `StringId`).

### Containment Tree (`Node`)
Every scope and declaration lives in **one containment tree** (`parent: NodeId`), from workspace root down to individual types:
`workspace → package → directory → file → [inline module/namespace] → type (struct/class/trait/interface/enum_sum)`
- `id: NodeId` (dense index)
- `canonical_id: [32]u8` (`BLAKE3` hash of canonical key)
- `parent: NodeId` (enclosing container in the same `nodes` pool)
- `kind`: `workspace | package | directory | file | namespace | module | class | struct | interface | trait | enum_sum | function | type_alias | external_stub`
- `rel_path: StringId` (POSIX `/`-normalized workspace-relative path, inherited by declarations from their enclosing file)
- `content_hash: [32]u8` (`BLAKE3` file hash on `.file` nodes)
- `primary_span: SourceSpan { file_node, line, col, end_line, end_col }`
- `visibility`: `public | package | private`
- `stereotype: StringId` (e.g., `struct`, `trait`, `sum-type`, `interface`, `class`)
- `member_start` / `member_len`: contiguous range in `members` (fields, variants, methods, associated types)

### Typed Semantic Edges (`Edge`)
- `from: NodeId`
- `to: NodeId`
- `kind`:
  - `inherits` (solid line, hollow triangle `—▷`)
  - `implements` (dashed line, hollow triangle `..▷` — explicit or Go/TS structural)
  - `composes` (solid line, filled diamond `◆—`)
  - `aggregates` (solid line, hollow diamond `◇—`)
  - `associates` (field/property reference `→`)
  - `depends_on` (import, param/return type usage `..>`)
  - `calls` (invocation edge for sequence / N-hop slices)
  - `re_exports` (module facade / barrel re-export)
- `resolution`: `exact_lsp | import_resolved | scip | syntactic_heuristic | unresolved`
- `multiplicity: ?StrId` (e.g., `1`, `0..1`, `1..*`, `*` inferred from Option/Vec/Slice/Array/Map)
- `label: ?StrId` (field name, role, or call site)

---

## 2. Paradigm Profile Translation Matrix
Instead of forcing every language into Java-style OOP, each language selects a **Paradigm Profile** (overridable in `uml.toml`):

| Paradigm / Languages | Source Construct | Canonical IR Representation | Visual Projection |
| :--- | :--- | :--- | :--- |
| **Classical OOP** (Java, C#, C++, Python) | `class`, `abstract class`, `interface` | `Type`, `Type(abstract)`, `Contract` | Standard 3-compartment UML box with `+`, `-`, `#`, `~` visibility |
| **Trait / Systems** (Rust, Zig, Swift) | `struct` + separate `impl` blocks | Merged into single `Type` entity (keeps multi-span provenance) | Single unified entity; `trait` rendered as `«trait»`, `impl Trait for T` as `Implements` (`..▷`) |
| **Algebraic / Sum Types** (Rust `enum`, Zig `union(enum)`, TS discriminated union) | Tagged union with payloads | `SumType` with `Variant` members | `«sum-type»` compartment listing variants and payload types |
| **Structural Typing** (Go, TypeScript) | `interface` satisfied implicitly | `Contract` + LSP/type-checked `Implements` edge | Dashed realization (`..▷`) tagged `«implicit»` when resolved via LSP |
| **Functional / Modular** (Elixir, OCaml, Haskell) | Module + Behaviour/Signature + ADTs | `Module` container + `SumType` + `Function` + `Calls`/`DependsOn` | Package boundary boxes with exported function surfaces and dataflow arrows |

---

## 3. Four-Layer Determinism Contract
1. **Canonical Symbol IDs:** Derived strictly from `(package_name, posix_rel_path, qualified_symbol_path, disambiguator_arity)`. Never incorporates memory addresses, thread IDs, timestamps, or absolute host paths.
2. **Total Ordering:** Before freezing the IR, sort:
   - `nodes[]` lexicographically by `canonical_id` (remapping dense `NodeId` indices across `parent`, `primary_span.file_node`, `members[]`, and `edges[]`)
   - `members[]` within each owning node by `(owner, kind, name, signature)`
   - `edges[]` by `(from, to, kind, label, source_span)` with duplicate edge coalescing.
3. **Async Isolation:** Parallel file parsing and batched LSP responses write into pre-indexed slots or merge via sorted buffers—never race-dependent append order.
4. **Pure Output:** No wall-clock timestamps, absolute paths, or unseeded PRNGs anywhere in Semantic IR, Scene IR, or emitted diagrams.
