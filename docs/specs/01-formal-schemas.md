# Spec 01 — Formal Configuration & Artifact Schemas

This specification defines the normative schemas, field types, defaults, canonical ordering rules, and validation constraints for all developer-facing and machine-consumed files in **codemap**.

---

## 1. `uml.toml` Configuration Schema

### 1.1 `[project]`
| Field | Type | Required | Default | Constraints & Semantics |
| :--- | :--- | :---: | :--- | :--- |
| `name` | `string` | Yes | — | Non-empty workspace identifier; used in root C4 / cluster labels. |
| `root` | `string` | No | `"."` | Relative path from `uml.toml` directory to workspace root. Must not escape via `..` outside repo. |
| `languages` | `string[]` | No | `[]` (auto-detect) | Explicit allow-list from supported IDs: `"zig"`, `"rust"`, `"typescript"`, `"go"`, `"python"`, `"java"`, `"cpp"`, `"c"`. |
| `respect_gitignore` | `bool` | No | `true` | Honors `.gitignore` and `.ignore` during Stage 01 deterministic walk. |

### 1.2 `[extract]`
| Field | Type | Required | Default | Constraints & Semantics |
| :--- | :--- | :---: | :--- | :--- |
| `mode` | `enum` | No | `"hybrid"` | `"syntax-only"` \| `"hybrid"` \| `"scip"`. |
| `lsp_timeout_ms` | `u32` | No | `5000` | Hard per-server circuit breaker (`100..60000`). |
| `max_lsp_inflight` | `u32` | No | `32` | Max pipelined JSON-RPC requests per server (`1..128`). |
| `scip_indexes` | `string[]` | No | `[]` | Workspace-relative paths to `.scip` binary index files (used in `"scip"` or `"hybrid"`). |

### 1.3 `[paradigm.<lang>]`
- **`[paradigm.rust]`**: `merge_inherent_impls: bool = true`, `enum_stereotype: string = "sum-type"`, `trait_stereotype: string = "trait"`.
- **`[paradigm.go]`**: `infer_implicit_interfaces: bool = true`, `embed_as_composition: bool = true`.
- **`[paradigm.typescript]`**: `merge_declaration_merging: bool = true`, `barrel_rollup: bool = false`.
- **`[paradigm.functional]`** *(applies to module-first languages)*: `module_as_namespace: bool = true`, `adt_stereotype: string = "adt"`.

### 1.4 `[views.<name>]`
`<name>` must match `^[a-z0-9][a-z0-9_-]*$`.

| Field | Type | Required | Default | Constraints & Semantics |
| :--- | :--- | :---: | :--- | :--- |
| `mode` | `enum` | Yes | — | `"clustered"` \| `"flat"` \| `"c4-rollup"` \| `"n-hop-slice"` \| `"sequence"` (legacy aliases: `"physical-clustered"`, `"pure-logical"`). |
| `lod` | `enum` | No | `"L2"` | `"L0"` (modules/clusters) \| `"L1"` (types) \| `"L2"` (public API) \| `"L3"` (all internals). |
| `direction` | `enum` | No | `"TB"` | `"TB"` \| `"LR"` \| `"BT"` \| `"RL"`. |
| `include` | `string[]` | No | `["**"]` | Workspace-relative glob patterns. |
| `exclude` | `string[]` | No | `[]` | Workspace-relative glob patterns (evaluated after `include`). |
| `visibility` | `enum` | No | `"public"` | `"public"` \| `"package"` \| `"all"`. |
| `edges` | `enum[]` | No | `["inherits","implements","composes","aggregates","associates"]` | Subset of: `"inherits"`, `"implements"`, `"composes"`, `"aggregates"`, `"associates"`, `"depends_on"`, `"calls"`. |
| `aggregate_multi_edges` | `bool` | No | `true` | Collapses parallel edges of the same `(from, to, kind)` into one labeled `1..*` edge. |
| `transitive_reduction` | `bool` | No | `false` | Removes redundant transitive `depends_on` edges (`A->B->C` drops `A->C`). |
| `collapse_external` | `bool` | No | `true` | Folds stdlib/third-party symbols into external stub nodes. |
| `group_depth` | `u8` | No | `2` | Folder nesting depth (`0..16`) for `clustered` / `c4-rollup`. |
| `entry_symbols` | `string[]` | Conditional | `[]` | **Required** when `mode` is `"n-hop-slice"` or `"sequence"`. |
| `max_hops` | `u8` | Conditional | `3` | Traversal bound (`1..16`) for `"n-hop-slice"` and `"sequence"`. |

### 1.5 `[guardrails]`
| Field | Type | Required | Default | Constraints & Semantics |
| :--- | :--- | :---: | :--- | :--- |
| `forbid_cycles` | `bool` | No | `true` | Runs Tarjan SCC on module/cluster dependency graph; any SCC with `len > 1` fails with `EXIT_GUARDRAIL_FAIL (1)`. |
| `deny` | `string[]` | No | `[]` | Rules formatted as `"<from_glob> -> <to_glob>"`. Any matching edge fails with `EXIT_GUARDRAIL_FAIL (1)`. |
| `allow` | `string[]` | No | `[]` | Optional explicit allow-list exceptions evaluated before `deny`. |

### 1.6 `[output]`
| Field | Type | Required | Default | Constraints & Semantics |
| :--- | :--- | :---: | :--- | :--- |
| `dir` | `string` | No | `"docs/diagrams"` | Output directory for `.scene.json` and emitted diagrams. |
| `emit_scene_ir` | `bool` | No | `true` | Writes `<view_name>.scene.json` deterministically. |
| `adapters` | `enum[]` | No | `["d2"]` | Subset of `"d2"`, `"plantuml"`, `"mermaid"`, `"dot"`. |

---

## 2. Diagram Scene IR Schema (`<view_name>.scene.json` — `v0.1.0`)

All arrays in `.scene.json` MUST be canonically sorted by `id` (or `seq` for `mode = "sequence"`), serialized with sorted object keys, 2-space indentation, LF line endings, and trailing newline.

```json
{
  "$schema": "https://json-schema.org/draft/2020-12/schema",
  "title": "CodeMapSceneIR",
  "type": "object",
  "required": ["schema_version", "diagram_kind", "view_name", "mode", "direction", "config_hash", "content_hash", "sources", "clusters", "nodes", "edges"],
  "additionalProperties": false,
  "properties": {
    "schema_version": { "type": "string", "pattern": "^0\\.1\\.[0-9]+$" },
    "diagram_kind": { "enum": ["class", "c4", "sequence"] },
    "view_name": { "type": "string" },
    "mode": { "enum": ["clustered", "flat", "c4-rollup", "n-hop-slice", "sequence"] },
    "direction": { "enum": ["TB", "LR", "BT", "RL"] },
    "config_hash": { "type": "string", "pattern": "^blake3:[0-9a-f]{64}$" },
    "content_hash": { "type": "string", "pattern": "^blake3:[0-9a-f]{64}$" },
    "sources": { "type": "object", "additionalProperties": { "type": "string", "pattern": "^blake3:[0-9a-f]{64}$" } },
    "clusters": {
      "type": "array",
      "items": {
        "type": "object",
        "required": ["id", "parent_id", "label", "kind"],
        "properties": {
          "id": { "type": "string" },
          "parent_id": { "type": ["string", "null"] },
          "label": { "type": "string" },
          "kind": { "enum": ["folder", "package", "namespace", "external_group"] }
        }
      }
    },
    "nodes": {
      "type": "array",
      "items": {
        "type": "object",
        "required": ["id", "cluster_id", "title", "stereotypes", "source_ref", "compartments"],
        "properties": {
          "id": { "type": "string" },
          "cluster_id": { "type": ["string", "null"] },
          "title": { "type": "string" },
          "stereotypes": { "type": "array", "items": { "type": "string" } },
          "source_ref": {
            "type": "object",
            "required": ["path", "line", "col", "end_line", "end_col"],
            "properties": {
              "path": { "type": "string" },
              "line": { "type": "integer", "minimum": 1 },
              "col": { "type": "integer", "minimum": 1 },
              "end_line": { "type": "integer", "minimum": 1 },
              "end_col": { "type": "integer", "minimum": 1 }
            }
          },
          "compartments": {
            "type": "array",
            "items": {
              "type": "object",
              "required": ["kind", "items"],
              "properties": {
                "kind": { "enum": ["fields", "methods", "variants", "exports"] },
                "items": { "type": "array", "items": { "type": "string" } }
              }
            }
          }
        }
      }
    },
    "edges": {
      "type": "array",
      "items": {
        "type": "object",
        "required": ["id", "from", "to", "kind", "resolution"],
        "properties": {
          "id": { "type": "string" },
          "from": { "type": "string" },
          "to": { "type": "string" },
          "kind": { "enum": ["inherits", "implements", "composes", "aggregates", "associates", "depends_on", "calls", "sync", "async", "return", "self_call"] },
          "label": { "type": "string" },
          "multiplicity": { "type": "string" },
          "seq": { "type": "integer", "minimum": 1 },
          "resolution": { "enum": ["exact_lsp", "import_resolved", "scip", "syntactic_heuristic", "unresolved"] }
        }
      }
    }
  }
}
```

### Content Hash Invariant
`content_hash` is computed as `BLAKE3` over the canonical JSON serialization of `{ schema_version, view_name, mode, direction, config_hash, clusters, nodes, edges }` (with `content_hash` itself excluded from the preimage).

---

## 3. Machine-Readable Diagnostic & Verification Schemas (`--json`)
- **`codemap diff --json` (`src/scene/diff.zig`):**
  `{ "schema_version": "0.1.0", "drifted": bool, "views": [{ "view_name": string, "status": "in_sync"|"drifted"|"missing_baseline"|"invalid_baseline", "committed_hash": string|null, "expected_hash": string, "sources_changed": string[], "nodes_added": string[], "nodes_removed": string[], "nodes_modified": string[], "edges_added": string[], "edges_removed": string[] }] }`
- **`codemap check --json` (`src/main.zig`):**
  `{ "schema_version": "0.1.0", "ok": bool, "exit_code": 0..4, "entities": u32, "edges": u32, "import_resolved": u32, "unresolved": u32, "violations": [{ "from": string, "to": string, "rule": string }], "cycles": string[][], "drift": ViewDiff[] }`
- **`DropRecord` (`codemap explain <view> --json`):**
  `{ "view_name": string, "dropped": [{ "target_id": string, "target_kind": "node"|"edge", "reason": "lod_filtered"|"visibility_filtered"|"exclude_glob"|"transitive_reduced"|"external_collapsed"|"multi_edge_aggregated"|"hop_limit", "rule": string }] }`
- **`InspectRecord` (`codemap inspect <symbol> --json`):**
  `{ "node_id": string, "canonical_name": string, "kind": string, "stereotypes": string[], "parent": string, "rel_path": string, "source_spans": [{ "path": string, "line": u32, "col": u32 }], "incoming": [...], "outgoing": [...] }`
