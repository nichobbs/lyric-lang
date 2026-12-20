# D1052: the JVM TIR lowering covers `newListWithCapacity` and `List.clear`

Status: accepted (docs/70 phase 4b, part 6; #8613).

## Decision

`newListWithCapacity[T](n)` of `Std.CollectionsHost`, which the standard library's `Std.Collections` functions (`mapKeys`, `mapValues`, `mapEntries`) call to size a result list, lowers as `new java.util.ArrayList(int)`, like `newList` and `newMap` (a generic extern the AST path wraps by name, which the TIR seam would otherwise refuse as a call of a generic function). `List.clear` lowers as `ArrayList.clear()`. The fixture `scripts/ci/jvm-via-tir/listcap.l` runs through both paths in `jvm-via-tir-e2e.sh`.
