# D1463 - MSIL substitutes type parameters inside a concrete `Map` field type (docs/70 phase 4c part 28)

**Status:** accepted; implemented. Extends D1299 (generic types and their fields in the typed IR lowering).

## Context

A field of a generic record, union case or protected type is registered in its open form, with the type's parameters as `MTypeVar`. `substTypeVars` closed it over a use's arguments for lists, arrays, closed generic instances and tuples, but not for a concrete `Map`, so a construction of `Registry[String, Int]` with a `Map[K, V]` field compared the value's `Dictionary<string, int>` with the unsubstituted `Dictionary<!0, !1>` and was refused (`generic_protected_self_test`, "a value of type CMAP[S,I] for a generic case field of type CMAP[T0;,T1;]").

## Decision

`substTypeVars` substitutes the key and value types of a `MConcreteMap`.

## Verification

`scripts/ci/msil-via-tir/generic_map_field.l` (7 of 8 functions from TIR, strict build, output identical to the AST build; the remaining one is a stdlib specialisation). Under `LYRIC_MSIL_TIR_STRICT=1`, `generic_protected_self_test` builds and passes 9 of 9; it refused one function before.
