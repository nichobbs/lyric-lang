# A foreign record is written in place through a writable place (docs/70 phase 3c, D926)

## What shipped

- The mode checker's V0015 no longer asks a `foreign record`'s fields for `var` (#9536), and T0157 accepts an element write of a foreign record's array field through a writable place (#9535), as docs/01 already said (its in-place writes are judged by T0180). An in-place write on a foreign record has an accepted spelling again; `llvm_c_abi_self_test.l`'s last case can move to the bridge pipeline.
- `modechecker_self_test.l` and `typechecker_self_test.l` pin the accepted and refused places.
