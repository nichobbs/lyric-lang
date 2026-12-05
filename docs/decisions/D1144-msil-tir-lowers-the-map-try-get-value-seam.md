# D1144: `tryGetValue` of the standard library's host seam is lowered in place, so the `Map` readers' instances lower from TIR (docs/70 phase 4c, part 8, slice 3)

**Status:** accepted; implemented. Extends D974 and D975.

## Context

D974 inlines a call of `mapGet` at a concrete type. Since D1094 and D1095 the standard library's generic functions are in the bundle as dependency-only TIR, so `Tir.Mono` also makes an instance of each (`mapGet[String, Int]`) and a call of one is a `Direct` call of the instance, not a generic call the inlining sees. The instance's body is `tryGetValue(m, key, value)`, a call of the generic `@externTarget` function of `Std.CollectionsHost` with an `out V` argument, which the lowering counted ("a call of a generic function: Std.CollectionsHost::tryGetValue", 375 of them in the census); the instance was dropped and each caller counted again ("a call of a function the code generator does not know: Std.Collections::mapGet[...]", over 700 more, with `mapKeys`/`mapValues` the same way).

## Decision

`lowerStdGeneric` lowers `tryGetValue` in place: the map, the key (as the map's key type) and the address of the `out` local or field (`lowerByrefArg`, as for any `out` argument), then `Dictionary.TryGetValue` (`DoTryGetValue`), leaving the `Bool`. The instances of `mapGet` and its callers lower from TIR, and a call of one is an ordinary call of a TIR-lowered instance (`__TirInstances`), with the same result as the inlined form.

## Verification

`scripts/ci/msil-via-tir/stdgenerics.l`: the `tryGetValue` and `mapGet` fallbacks are gone (10 of 13 functions lower; the three that remain are the AST middle end's own copies with no TIR body); output identical to the AST build. The census (`scripts/ci/msil-via-tir-census.sh`) before and after is in the progress entry.
