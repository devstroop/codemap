# Contributing to CodeMap

Thank you for contributing to **CodeMap**. Every change must preserve **bit-for-bit determinism**, **zero memory leaks** (`std.testing.allocator`), and **clean module layering**.

---

## Development Setup

1. Install **Zig `0.17.0`** (matching `.zigversion`).
2. Run the full test suite (including the 100x permuted-order chaos gate, 7-language golden fixture suite, and `-j 1` vs `-j 4` parallel determinism test):

```bash
zig build test
```

If building without host `libtree-sitter`:

```bash
zig build test -Dtreesitter=false
```

---

## Pre-Commit Checklist

1. **Format Zig code**:
   ```bash
   zig fmt --check src build.zig
   ```
2. **Run all tests**:
   ```bash
   zig build test
   ```
3. **Self-hosted dogfooding check**:
   ```bash
   zig build run -- gen --no-lsp -j 4
   zig build run -- check --fail-on-drift --no-lsp
   ```

---

## Architecture Layering Rules

CodeMap enforces its own module boundaries via `/uml.toml` (`[guardrails]`):

- `src/ir/**` must not depend on `src/emit/**`.
- `src/view/**` must not depend on `src/extract/**`.
- Dependency cycles across modules are forbidden (`forbid_cycles = true`).

---

## Adding a New Language

Follow the 5-step onboarding contract in [`docs/08-language-plugin-contract.md`](./docs/08-language-plugin-contract.md):
1. Register the file extension and default LSP binary in `src/workspace/root.zig`.
2. Vendor the Tree-sitter C grammar under `vendor/grammars/<lang>/` and wire it in `build.zig` and `src/extract/treesitter.zig` (with fallback extraction in `src/extract/root.zig`).
3. Add a golden fixture under `tests/fixtures/<lang>/` and wire it into `build.zig` and `src/root.zig`.
4. Verify determinism across permuted file orders and `-j N` worker counts.
