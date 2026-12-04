# D1087: the JVM TIR lowering lowers `Set` values

Status: accepted (docs/70 phase 4b, part 7; #8613). Extends D949 (`List`) and D981 (`Map`).

## Decision

A `Set[T]` is the host `java.util.HashSet` (`extern type Set[T]` of the JVM `Std.CollectionsHost`). `Std.CollectionsHost.newSet[T]()` is `new HashSet()`, and the builtins the builder records by name lower as the AST lowering's `HashSet` calls: `Set.count` is `size`, `Set.contains`, `Set.add` and `Set.remove` box the element and call the `HashSet` method of that name; `add` and `remove` answer a `Bool` that a statement discards. The `Std.Set` functions (`setAdd`, `setContains`, `setRemove`, `setSize`) are generic functions of another package and lower as instances at their concrete element types (D990); a `Byte` element still falls back (it is rejected at the boxing, D1024). `for` over a `Set` and the set algebra of `Std.Set` stay on the AST path.

The fixture `scripts/ci/jvm-via-tir/sets.l` runs through both paths in `jvm-via-tir-e2e.sh` with `Int` and `String` elements.
