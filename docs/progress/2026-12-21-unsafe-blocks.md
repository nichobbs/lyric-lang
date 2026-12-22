# unsafe blocks type-check, build and prove (#10258)

Date: 2026-12-21

A statement-position `unsafe { }` failed with `I0002` in every package, and past that every backend refused the `XUnsafe` node. Now the checker records its type, the typed IR carries a plain block, and the verifier gives it the semantics docs/15 section 4.1 specified: no obligations from the block, its assertions assumed by what follows (D1545). `lyric prove --json` lists each block under `assumptions.assumes`. Tests: `verifier_self_test.l` (two cases), `modechecker_self_test.l`, `tir_build_self_test.l` and `block_shadow_self_test.l` (runs on dotnet and the JVM), and `scripts/ci/prove-assumptions.sh` over `examples/prove-assumptions/unsafe`. `assume` itself stays open on #10258.
