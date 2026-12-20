# D1101: the JVM TIR lowering lowers `for` over host collections

Status: accepted (docs/70 phase 4b, part 7; #8613). Extends D1099.

## Decision

`for x in c { body }` over a `Set[T]` (`java.util.HashSet`), the key view of a `Map[K, V]` (`java.util.Set`, elements `K`) or its value view (`java.util.Collection`, elements `V`) lowers from TIR with the collection's `Iterator` (`Iterable.iterator`, then `hasNext` and `next` through `Iterator`), each element unerased to the loop variable's type; `break` and `continue` (which re-checks `hasNext`) work as in the other loops. Iteration order is the host's, as on the AST path. A `for` loop pattern other than a binding or `_`, a loop over a generator (the checker's `Int`-typed iterator) and over a `String` stay on the AST path.

The fixture `scripts/ci/jvm-via-tir/setloops.l` runs through both paths in `jvm-via-tir-e2e.sh`.
