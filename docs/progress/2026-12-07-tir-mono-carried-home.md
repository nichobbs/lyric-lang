# 2026-12-07: carried instances live in the consumer; the provider is asked once (D1213)

docs/70 phase 3c part 11, slice 5.

- `MonoResult.carriedHome` and `instancesByPackage` place an instance of a carried generic in the package that first calls it; the provider's misses are cached. Also records that `Msil.Bridge` runs `Tir.Loops` (D1212, #9804): the MSIL "a loop invariant" fallback is gone.
