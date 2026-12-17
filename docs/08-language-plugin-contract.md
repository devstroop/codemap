# 08 — Language Plugin & Grammar Onboarding Contract

Adding support for a new programming language requires **zero changes** to the Semantic IR, View Projector, Guardrails, or Diagram Emitters. Each language implements a 5-step onboarding contract:

## Step 1 — Vendor Grammar & Register `LanguageId` (`vendor/grammars/`, `build.zig`, `src/workspace/root.zig`)
- Vendor the Tree-sitter C grammar sources (`parser.c`, optional `scanner.c`, `LICENSE`, and `tree_sitter/` headers) under `vendor/grammars/<lang>/src/`.
- Wire the C sources into `build.zig` under `if (enable_treesitter)` with `-std=c11` and `-fno-sanitize=undefined`.
- Register the `LanguageId` enum variant and file extensions in `src/workspace/root.zig`.

## Step 2 — Implement Tier 1 Tree-sitter Walker & Fallback (`src/extract/treesitter.zig` + `src/extract/root.zig`)
- Add the extern `tree_sitter_<lang>()` declaration and direct AST node walker in `src/extract/treesitter.zig` (Zig itself uses native `std.zig.Ast`).
- Extract declarations, visibility, fields, methods, enum variants, imports, full source spans (`line`, `col`, `end_line`, `end_col`), and `UnresolvedRef` entries into the per-file `FileExtractResult` (cached in `src/extract/l1_cache.zig`).
- Provide a pure-Zig syntactic fallback in `src/extract/root.zig` so `-Dtreesitter=false` builds continue to pass.

## Step 3 — Wire Tier 1.5 Offline Import Resolution (`src/extract/root.zig`)
- Add offline cross-file import/include resolution rules for the language's module/package syntax, tagging resolved edges as `import_resolved`.
- Declare any paradigm merge rules (e.g., merging split `impl` blocks or header/source pairs into one `NodeId`, setting stereotypes such as `trait` or `sum-type`).

## Step 4 — Register LSP Profile (`src/extract/lsp.zig`)
- Configure the default LSP server binary and command-line arguments (e.g., `kotlin-language-server`, `elixir-ls`).
- Declare supported Tier 2 capabilities (`definition`, `typeDefinition`, `typeHierarchy`, `implementation`, `callHierarchy`).

## Step 5 — Add Golden Fixture & Chaos Gate (`tests/fixtures/<lang>/`, `build.zig`, `src/root.zig`)
- Add a curated mini-repository under `tests/fixtures/<lang>/` exercising types, members, visibility, and cross-file references.
- Wire the fixture as an anonymous import in `build.zig` and add golden assertions in `src/root.zig`.
- Verify `zig build test -Dtreesitter=true`, `zig build test -Dtreesitter=false`, and the 100× permuted-order chaos determinism gate pass with zero byte diffs.
