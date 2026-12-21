# assume removed; assumptions.unsafeBlocks (D1546, #10258)

Date: 2026-12-21

`assume(...)` had no meaning anywhere but the mode checker, so it is removed together with `V0009` and the LSP "Wrap in unsafe" quick fix; `unsafe { assert(phi) }` is the way to assume a fact. The `--json` field `assumptions.assumes` is now `assumptions.unsafeBlocks`, the human line counts `unsafe` blocks, and docs/15, docs/01, docs/13, docs/17, the book and the skill follow. `modechecker_self_test.l` and `scripts/ci/prove-assumptions.sh` cover the new shape.
