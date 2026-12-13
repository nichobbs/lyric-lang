# MSIL: a slice's toArray lowers from the typed IR and T0121 is a dead-body diagnostic (docs/70 phase 4c part 19, D1384)

Two findings of the strict-for-every-package census are closed. `slice.toArray` is the identity in `Msil.TirLower` (fixture `scripts/ci/msil-via-tir/slice_to_array.l`), and the AST lowering's T0121 erased-receiver refusal goes through `deadBodyOrPanicMsil`, so a package that skips the AST monomorphiser no longer fails on a dead body (`lyric-ui` tests). #10013 and #10014 remain open.
