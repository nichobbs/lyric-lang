# 2026-12-07: MSIL lowers loop invariants through `Tir.Loops` (D1212)

docs/70 phase 3c part 11, slice 4.

- `Msil.Bridge` runs `pipeLoopsTir` as the JVM and native bridges do, so the "a loop invariant" fallback (13 functions in the 2026-12-07 MSIL census) is gone. Pinned by `msil-via-tir/loopinvariants.l`.
