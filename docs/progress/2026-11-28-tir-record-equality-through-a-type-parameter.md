# TIR record equality through a type parameter (docs/70 phase 3c, D888)

## What shipped

- `Lyric.Tir.Build`: `buildRecordEqFn` writes `__eq(a, b)` per non-generic structural record from the checker's `RecordEqSite`; `PackageBuild.eqFns` carries them (propagate, loops and unsigned pass the field through).
- `Lyric.Tir.Mono`: `==`/`!=` at a record bound through a type parameter becomes a call of that record's `__eq`; identity records keep `IoEq`.
- `Lyric.Tir.Build`: an `==`/`!=` at a structural record with no checker site (a body copied by the AST monomorphiser) builds the site with the checker's `buildRecordEqSite` and expands it.
- `tir_build_self_test.l`, `tir_mono_self_test.l`, `scripts/ci/native-via-tir/recordeqgeneric.l` and `native-via-tir-e2e.sh` (with AddressSanitizer) pin it.
- Unblocks 4a part 10 deleting the native AST path for generic code that compares records.
