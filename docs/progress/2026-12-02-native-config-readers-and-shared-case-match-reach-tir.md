# Config field readers and shared-case matches reach the TIR (docs/70 phase 3c, D1002, #8613)

The native strict census of 2026-12-02 listed 109 functions with no TIR body and 18 matches the builder did not prove exhaustive.

- A config block's field readers (`__lyric_mvinit_<Block>__<field>`) are added before the type check (`hoistConfigReaders`), so the TIR builder builds them; the `val Block.field` items are still added after the check.
- A `match` on a bare case name several enums share is proved exhaustive against the first owner whose cases include every case the arms test (`settleSharedCaseScrutinee`), where the proof used to run on an error type.
- The checker's `__lyric_str_N` / `__lyric_cov_N` helpers are AST-only by design and no longer counted as fallbacks; they go with the native AST path.

Covered by `native-via-tir/config.l` and `native-via-tir/sharedcase` in `scripts/ci/native-via-tir-e2e.sh`.
