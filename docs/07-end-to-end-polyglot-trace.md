# 07 — End-to-End Concrete Polyglot Trace

This worked example traces a polyglot mini-workspace (**Rust + Go + TypeScript**) through every stage of the `codemap` pipeline so any engineer or agent can verify the exact data shapes at each boundary.

## Step 1 — Raw Polyglot Workspace Files
Files are discovered in lexicographical POSIX path order and hashed with `BLAKE3`:
- `crates/auth/src/jwt.rs` — `pub struct JwtVerifier { key: Vec<u8> }` + `impl TokenVerifier for JwtVerifier { ... }`
- `services/gateway/auth.go` — `type Verifier interface { Verify(t string) }` + `type Gateway struct { v Verifier }`
- `web/src/index.ts` — `export { ApiClient } from './client';`

## Step 2 — Tier 1: Structural / Tree-sitter Skeleton + `UnresolvedRef[]`
Each file is parsed inside `parse_scratch_arena` (reset per file). Same-file declarations are extracted immediately; cross-file unknowns enter a sorted `UnresolvedRef` queue:
- `Entity(JwtVerifier)` at `jwt.rs:2` + `ImplBlock(JwtVerifier, trait=?)` at `jwt.rs:3`
- `Entity(Gateway)` with `fields=[v: ?]` at `auth.go:5`
- `ReExport(ApiClient -> './client')` at `index.ts:1`
- **Sorted `UnresolvedRef[]`:**
  - `[0]` `file=jwt.rs`, `line=3`, `col=6`, `kind=TraitBound`
  - `[1]` `file=auth.go`, `line=5`, `col=25`, `kind=FieldType`
  - `[2]` `file=index.ts`, `line=1`, `col=10`, `kind=ReExport`

## Step 3 — Tier 2: On-Demand LSP Resolution Patches
Only the 3 files with unresolved coordinates are opened via `textDocument/didOpen`. Responses are buffered by `req_id`:
- **`rust-analyzer`:** `req[0]` `definition` → `traits.rs::TokenVerifier`
- **`gopls`:** `req[1]` `typeDefinition` → `auth.go::Verifier`; `req[1b]` `implementation` → `JwtProxy` tagged `«implicit»`
- **`typescript-language-server`:** `req[2]` `definition` → `client.ts::ApiClient`

## Step 4 — Frozen Canonical Semantic IR (SoA + `BLAKE3`)
Rust `struct` + `impl` blocks merge into a single logical `EntityId` while retaining multi-span provenance (`[jwt.rs:2, jwt.rs:3]`). All pools are canonically sorted via `std.mem.sort`:
- `nodes[4]`: `canonical_id = BLAKE3("auth::JwtVerifier")`, `parent = NodeId("crates/auth/src/jwt.rs")`, `kind = .struct`
- `edges[12]`:
  - `(JwtVerifier -> TokenVerifier, Implements, ExactLsp)`
  - `(JwtProxy -> Verifier, Implements, ExactLsp, «implicit»)`
  - `(Gateway -> Verifier, Associates, ExactLsp)`

## Step 5 — View Projection (`uml.toml`: `clustered`, `L2`)
The View Projector runs inside a scoped `view_arena`:
- **Clusters:** `['crates/auth', 'services/gateway']` (at `group_depth = 2`)
- **Dropped:** `JwtVerifier.key` (private) → logged as `DropRecord { reason: below_visibility }` for `codemap explain`
- **Folded:** `Vec<u8>` → collapsed into `ExternalStub('alloc')`

## Step 6 — Versioned Scene IR → External Diagram Emitters
- **Scene IR (`.scene.json`):** Stamped with `schema_version = "0.1.0"`, `config_hash`, and `content_hash`. Contains layout-independent clusters, UML compartments, and typed edges with `resolution: "exact_lsp"`.
- **External Emitters:** Emits bit-identical D2, Mermaid, PlantUML, or Graphviz DOT for external rendering and preview engines.
