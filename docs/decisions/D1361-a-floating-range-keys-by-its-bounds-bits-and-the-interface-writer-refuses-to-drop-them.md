# D1361: a floating range is keyed by the bits of its bounds, and the interface writer refuses to drop them (docs/70 phase 4b part 19)

**Status:** accepted; implemented. Follows D1327 (floating bounds of `TRefined`, interface format 12) and takes up three review suggestions of docs/70 phase 4b part 17.

## Decision

- `Tir.Mono`'s `tyKey` writes a floating bound as `bits:<doubleToBits>`, as the interface dump already does, so `-0.0` and `0.0` are two keys and two instances of a generic called at `Double range -0.0 ..= 1.0` and `Double range 0.0 ..= 1.0` do not share one (the rendered decimal gave them one key).
- `putTy` writing a `TRefined` with a floating bound below format 12 sets the writer's error (`writeFail`) instead of silently writing the integer bounds alone, which would read back as an open range.
- `scripts/ci/jvm-via-tir/floatrangepanic.l` pins the `Float` form of `emitFloatRangeGuard`'s panic (a value outside the range and a NaN panic `RangeViolated` on both lowerings), beside `doublerangepanic.l`.

## Verification

`floatrangepanic.l` in `jvm-via-tir-e2e.sh`: both builds panic `RangeViolated ... Float range 0.0 ..= 1.0` after printing `0.75`; 3 of 3 functions from TIR. A literal argument to a `Float range` parameter (`probability(0.75)`) still fails in the builder ("no case for an argument conversion from Double to Float range"), so the fixture binds a `Float` first; that is a separate builder gap.
