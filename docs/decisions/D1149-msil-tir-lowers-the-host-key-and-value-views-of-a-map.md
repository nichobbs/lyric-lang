# D1149: `dictGetKeys` and `dictGetValues` are lowered from TIR on dotnet (docs/70 phase 4c, part 8, slice 5)

**Status:** accepted; implemented. Extends D1146.

## Context

`mapKeys` and `mapValues` of the standard library snapshot the host's key and value views: `for k in dictGetKeys(m) { result.add(k) }`. `dictGetKeys` and `dictGetValues` are generic `@externTarget` functions of `Std.CollectionsHost`, which the AST lowering inlines as `Dictionary.get_Keys()` and `get_Values()` (an `MExternEnumerable` of the key or value type). The TIR lowering counted the call ("a call of a generic function: Std.CollectionsHost::dictGetKeys", 152 functions, and the callers of the dropped `mapKeys` instances, about 120 more).

## Decision

`lowerStdGeneric` lowers both in place with `MDictOp(DoGetKeys)` and `MDictOp(DoGetValues)` over the map's concrete key and value types, leaving the host view on the stack. Its only consumer is the `for` of D1146 (the view has no MSIL type of its own; a call whose result goes anywhere else stays a counted fallback).

## Verification

`scripts/ci/msil-via-tir/mapviews.l` counts and sums and joins through `mapKeys` and `mapValues`; output identical to the AST build.
