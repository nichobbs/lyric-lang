# D1466 - MSIL holds sets and maps of tuples as the AST lowering does, from the typed IR (docs/70 phase 4c part 29)

**Status:** accepted; implemented. Extends D1450 and D1456.

## Context

`structural_equality_collections_self_test` and `erased_receiver_narrowing_self_test` were refused on `HashSet[(Int, Int)]` locals and results and on `Map[String, (Int, Int)]` parameters: the AST lowering holds a set with a tuple element as `HashSet<object>` and a map with a tuple in either position as `Dictionary<object, object>` (`MAP[O,O]` in its signatures), every element boxed, while the typed IR gave the map its own key and value types.

## Decision

The ABI is mirrored exactly; the AST registration is unchanged. One helper, `mapElemTys`, gives the key and value types of every map operation (all of them take their element types from `mapTys`): a tuple in either position makes both `object`, and `lowerElem` boxes a scalar stored into an `object` slot. `setElemTy` gives a tuple element `object`. A signature the AST lowering registered as `MMapOf(object, object)` agrees with the typed IR's `MConcreteMap(object, object)` (`erasedMapAgrees`, used by the parameter, result and call checks): both are `Dictionary<object, object>` at run time.

Whether the ABI should change once the AST lowering is deleted (typed maps of tuples) is a separate decision; it needs the restored packages' signatures to move with it.

## Verification

`structural_equality_collections_self_test` (12 of 12) and `erased_receiver_narrowing_self_test` (7 of 7) build and pass under `LYRIC_MSIL_TIR_STRICT=1`.
