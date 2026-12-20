# D973: the MSIL TIR lowering covers host `Map` values and `String.substring` and `String.contains` (docs/70 phase 4c)

Status: accepted; shipped. Slice 16 of the plan of D961, second of part 2: the fallback histogram put `Map.containsKey` (332), `String.substring` (234) and `List.count` of non-scalar lists next after `Option` and `Result`.

## Decision

A host `Map[K, V]` (`System.Collections.Generic.Dictionary`2`) whose key and value have MSIL types other than `Unit` is the `MConcreteMap` the AST lowering gives it. `newMap`, `Map.count`, `add`, `set` (both `set_Item`, insert or replace on every target, docs/01), `containsKey`, `containsValue` and `remove` lower to the `MDictOp` operations of the AST lowering, keys and values passed through the same element-type check as list elements. `String.substring` (`start, length` and `start` forms) and `String.contains` call the `Substring` and `Contains` members the AST lowering registered (`TirTokens` gains the three). Everything else on `Map` (`mapGet`, `mapKeys`, generic helper functions) stays a fallback until generic functions are instantiated.

D972's `hasBinding` now sees bindings nested in constructor, tuple and record patterns, so an or-pattern whose alternatives bind (`case Ok(x) | Err(x)`) stays on the AST path instead of lowering each alternative into the same arm-local; `block_shadow_self_test` caught it.

## Verification

`scripts/ci/msil-via-tir/maps.l` runs both ways with every function lowered; `or_binding.l` pins the or-pattern fallback.
