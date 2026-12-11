# D1327: the typed IR carries floating range bounds and the JVM lowers their checks (docs/70 phase 4b part 17)

**Status:** accepted; implemented. Extends D1285 (range checks as `CvRangeCheck` nodes), D1305 (range comparisons) and D1308 (the tolerated set; the family of #9920). Interface format 12.

## Problem

`Ty.TRefined` held integer bounds only (`lo`, `hi: Option[Long]`). The checker folds a bound with `exprLiteralLong`, so `Double range 0.0 ..= 1.0` reached the typed IR with no bounds at all and rendered as `Double range MIN ..= MAX`. The JVM lowering therefore refused a `CvRangeCheck` on a `Double` (`a range check on Double`) and a parameter of such a type, and `range_subtype_self_test` (`halveRatio`, `probability`) and one more function stayed on the AST path (#9920). An integer literal used as the bound of a `Double` range (`Double range 0 ..= 1`) was held as `Long` bounds over a floating type, which no lowering could read.

## Decision

1. `TRefined(underlying, lo, hi, hiInclusive, loF, hiF)` gains `loF`, `hiF: Option[Double]`. A range over `Double` or `Float` sets only `loF`/`hiF` (and leaves `lo`/`hi` absent, integer literals converted); every other range sets only `lo`/`hi`. `tyEq`, `renderTy` (`Double range 0.0 ..= 1.0`), the substitution functions, Mono's keys and the verifier compare and carry them.
2. The checker is not changed: `TyRefined` already keeps the type as written (`source`). The builder (`Lyric.Tir.Build.refinedTy`) and the interface converter read the floating bounds from it with the parser's `foldLiteralBound` (`Lyric.TypeChecker.refinedLoDouble`/`refinedHiDouble`), negation and parentheses folded. A `Float` range's bounds are the literal rounded to binary32 (`LiteralBound.f32`, D155), which is what the AST path checks against.
3. Interface format 12 writes the two bounds after `hiInclusive` as IEEE 754 bit patterns; readers still accept 8 to 11 (no floating bounds). The interface builder no longer fails (`a range bound that is not an integer literal`) on a floating bound, and `Lyric.Iface.Items` renders them back as float literals.
4. The JVM lowers `CvRangeCheck`, the compound-assignment check and the entry guard of an `in` parameter over `Double` and `Float` (`emitFloatRangeGuard`): `dcmpl`/`fcmpl` against the lower bound and `dcmpg`/`fcmpg` against the upper one, so a NaN fails the check on both ends, as the AST path's `v >= lo and v <= hi` does. The panic text is `RangeViolated: <subject> must be in Double range 0.0 ..= 1.0`. The two `strictTolerated` prefixes of #9920 are removed.
5. MSIL and native do not read the new fields: MSIL refuses a refined type that is not `Int` and native refuses `a range check on Double`, as before, so neither changes. They may read `loF`/`hiF` in their own slices.

## Consequences

The rendering of a `Float` bound in the panic text is the binary32 value's shortest `Double` text (`0.10000000149011612` for `0.1`), where the AST path prints the source spelling; a bound written with the exact binary32 value (`0.0`, `100.0`, `0.5`) is identical on both. The text of a `Double` bound is `toString` of the folded value, so `1e3` prints `1000.0`.

## Verification

`tir_self_test` (equality and rendering of floating bounds), `tir_build_self_test` (a closed, negated, half-open and open-ended `Double` range, an integer range unchanged, a `Float` range rounded to binary32), `iface_self_test` (round trip of a `Double` and a `Float` range at format 12; the dump header now reads `format 12`), the fixtures `scripts/ci/jvm-via-tir/doublerange.l` (6 of 6 functions from TIR, output identical to the AST path) and `doublerangepanic.l` (a NaN panics on both lowerings), and `range_subtype_self_test` on `--target jvm`.
