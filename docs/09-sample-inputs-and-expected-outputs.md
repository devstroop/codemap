# 09 — Concrete Sample Inputs & Expected Outputs (Golden Reference)

This document defines exact **Input → Expected Output** contracts for `codemap`. Any future implementation or contributor can validate extraction, determinism, view projection, guardrails, and external diagram emission directly against these golden samples.

---

## 1. Sample Input Workspace (`sample-polyglot/`)

### Directory Layout
```text
sample-polyglot/
├── uml.toml
├── crates/auth/src/
│   ├── lib.rs
│   └── jwt.rs
└── services/gateway/
    └── handler.go
```

### Input File 1: `crates/auth/src/lib.rs`
```rust
pub trait TokenVerifier {
    fn verify(&self, token: &str) -> Result<Claims, AuthError>;
}
pub struct Claims {
    pub sub: String,
    pub exp: u64,
}
```

### Input File 2: `crates/auth/src/jwt.rs`
```rust
use crate::TokenVerifier;

pub struct JwtVerifier {
    secret: Vec<u8>,          // private field -> hidden at L2
    pub issuer: String,       // public field  -> visible at L2
}

impl TokenVerifier for JwtVerifier {
    fn verify(&self, token: &str) -> Result<Claims, AuthError> {
        todo!()
    }
}
```

### Input File 3: `services/gateway/handler.go`
```go
package gateway

type Verifier interface {
    Verify(token string) error
}

type HttpGateway struct {
    auth Verifier             // private field -> hidden at L2, but Associates edge kept if L1/L2 edges enabled
}

type LocalVerifier struct{}
func (l *LocalVerifier) Verify(token string) error { return nil } // implicit Go interface satisfaction
```

### Input File 4: `uml.toml`
```toml
[project]
name = "sample-polyglot"
languages = ["rust", "go"]

[views.core_uml]
mode = "clustered"
lod = "L2"
group_depth = 2
visibility = "public"
collapse_external = true
edges = ["implements", "associates", "depends_on"]

[guardrails]
forbid_cycles = true
deny = ["crates/auth/** -> services/gateway/**"]
```

---

## 2. Expected Output A — Canonical Diagram Scene IR (`core_uml.scene.json`)

```json
{
  "schema_version": "0.1.0",
  "view_name": "core_uml",
  "mode": "clustered",
  "direction": "TB",
  "config_hash": "blake3:4a91c0...",
  "content_hash": "blake3:9f22b7...",
  "clusters": [
    { "id": "cluster:crates/auth", "parent_id": null, "label": "crates/auth", "kind": "folder" },
    { "id": "cluster:services/gateway", "parent_id": null, "label": "services/gateway", "kind": "folder" }
  ],
  "nodes": [
    {
      "id": "ent:rust:auth:Claims",
      "cluster_id": "cluster:crates/auth",
      "title": "Claims",
      "stereotypes": ["struct"],
      "source_ref": { "path": "crates/auth/src/lib.rs", "line": 4 },
      "compartments": [
        { "kind": "fields", "items": ["+ sub: String", "+ exp: u64"] }
      ]
    },
    {
      "id": "ent:rust:auth:JwtVerifier",
      "cluster_id": "cluster:crates/auth",
      "title": "JwtVerifier",
      "stereotypes": ["struct"],
      "source_ref": { "path": "crates/auth/src/jwt.rs", "line": 3 },
      "compartments": [
        { "kind": "fields", "items": ["+ issuer: String"] },
        { "kind": "methods", "items": ["+ verify(token: &str) -> Result<Claims, AuthError>"] }
      ]
    },
    {
      "id": "ent:rust:auth:TokenVerifier",
      "cluster_id": "cluster:crates/auth",
      "title": "TokenVerifier",
      "stereotypes": ["trait"],
      "source_ref": { "path": "crates/auth/src/lib.rs", "line": 1 },
      "compartments": [
        { "kind": "methods", "items": ["+ verify(token: &str) -> Result<Claims, AuthError>"] }
      ]
    },
    {
      "id": "ent:go:gateway:HttpGateway",
      "cluster_id": "cluster:services/gateway",
      "title": "HttpGateway",
      "stereotypes": ["struct"],
      "source_ref": { "path": "services/gateway/handler.go", "line": 7 },
      "compartments": []
    },
    {
      "id": "ent:go:gateway:LocalVerifier",
      "cluster_id": "cluster:services/gateway",
      "title": "LocalVerifier",
      "stereotypes": ["struct"],
      "source_ref": { "path": "services/gateway/handler.go", "line": 11 },
      "compartments": [
        { "kind": "methods", "items": ["+ Verify(token: string) -> error"] }
      ]
    },
    {
      "id": "ent:go:gateway:Verifier",
      "cluster_id": "cluster:services/gateway",
      "title": "Verifier",
      "stereotypes": ["interface"],
      "source_ref": { "path": "services/gateway/handler.go", "line": 3 },
      "compartments": [
        { "kind": "methods", "items": ["+ Verify(token: string) -> error"] }
      ]
    }
  ],
  "edges": [
    {
      "from": "ent:rust:auth:JwtVerifier",
      "to": "ent:rust:auth:TokenVerifier",
      "kind": "implements",
      "resolution": "exact_lsp"
    },
    {
      "from": "ent:go:gateway:HttpGateway",
      "to": "ent:go:gateway:Verifier",
      "kind": "associates",
      "label": "auth",
      "resolution": "exact_lsp"
    },
    {
      "from": "ent:go:gateway:LocalVerifier",
      "to": "ent:go:gateway:Verifier",
      "kind": "implements",
      "stereotypes": ["implicit"],
      "resolution": "exact_lsp"
    }
  ]
}
```

---

## 3. Expected Output B — External Adapter Output (D2)

### D2 (`docs/diagrams/core_uml.d2`)
```d2
"crates/auth": {
  TokenVerifier: {
    shape: class
    "<<trait>>": ""
    "+verify(token: &str)": "Result<Claims, AuthError>"
  }
  JwtVerifier: {
    shape: class
    "+issuer": "String"
    "+verify(token: &str)": "Result<Claims, AuthError>"
  }
  Claims: {
    shape: class
    "+sub": "String"
    "+exp": "u64"
  }
  JwtVerifier -> TokenVerifier: "implements" {
    style.stroke-dash: 4
    target-arrowhead.shape: triangle
    target-arrowhead.style.filled: false
  }
}

"services/gateway": {
  Verifier: {
    shape: class
    "<<interface>>": ""
    "+Verify(token: string)": "error"
  }
  LocalVerifier: {
    shape: class
    "+Verify(token: string)": "error"
  }
  HttpGateway: {
    shape: class
  }
  LocalVerifier -> Verifier: "«implicit»" {
    style.stroke-dash: 4
    target-arrowhead.shape: triangle
    target-arrowhead.style.filled: false
  }
  HttpGateway -> Verifier: "auth"
}
```

---

## 4. Expected Output C — Observability, Explain & CI Guardrails

### `codemap explain core_uml --symbol JwtVerifier.secret`
```text
Symbol:   crates::auth::JwtVerifier.secret
Source:   crates/auth/src/jwt.rs:4
Status:   DROPPED from view [core_uml]
Reason:   below_visibility_threshold (member visibility = Private; view requires Public)
Rule:     uml.toml -> [views.core_uml].visibility = "public"
```

### `codemap check --fail-on-drift --explain-drift` (When someone imports `gateway` inside `auth`)
```text
FAIL [guardrail:deny] Forbidden layer dependency detected:
  crates/auth/src/jwt.rs:1 -> services/gateway/handler.go:3
  Rule: deny = ["crates/auth/** -> services/gateway/**"]

FAIL [drift:core_uml] content_hash mismatch (expected blake3:9f22b7..., got blake3:1c84e2...)
  + Edge added: JwtVerifier -> HttpGateway (depends_on)
  Run `codemap gen --view core_uml` to update committed diagrams.
```
