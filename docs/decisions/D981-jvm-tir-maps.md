# D981: `Map` values are lowered from TIR on the JVM (docs/70 phase 4b, slice 18)

Status: accepted; shipped for maps. Slice 18 of the plan of D930; the machinery is D949's.

## Decision

A `Map[K, V]` is a `java.util.HashMap` on the JVM (the checker types it `extern java.util.HashMap`2[K, V]`). `Std.CollectionsHost::newMap()` lowers to `new HashMap()`. The members the builder records by name lower to the `HashMap` calls of the AST lowering: `Map.count` (`size`), `Map.add(k, v)` and `Map.set(k, v)` (`put`, the previous value popped, as the AST lowering overwrites), `Map.containsKey`, `Map.containsValue`, and `Map.remove(k)`, which is `keySet().remove(k)` (an `invokeinterface` on `java.util.Set`): the checker types it `Bool`, true when the key was present, which `HashMap.remove` (it returns the old value) cannot say for a key mapped to null. Keys and values cross the `Object` slots boxed (`lowerBoxed`). An index read `m[k]` is `get(Object)` leaving an `Object`, which the erasure pass's `CvUnerase` casts to the node's type; an index assignment `m[k] = v` is `put` with the value the pass has wrapped in `CvErase`.

`for` over a map, sets, `Map.get`-style members the builder does not record by name, and the other host collections stay on the AST path.

## Verification

`scripts/ci/jvm-via-tir/maps.l` (construction, `add`, index assignment, `containsKey`, `remove` of a present and an absent key, `count`, `Int` and `String` keys) is built both ways by `jvm-via-tir-e2e.sh`; all five functions are lowered from TIR.
