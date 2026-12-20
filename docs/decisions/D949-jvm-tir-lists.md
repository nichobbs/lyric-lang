# D949: `List` values are lowered from TIR on the JVM (docs/70 phase 4b, slice 17)

Status: accepted; shipped for lists. Slice 17 of the plan of D930.

## Decision

A `List[T]` is a `java.util.ArrayList` on the JVM (the checker types it `extern java.util.ArrayList`1[T]`): `jvmTyOf` maps a host type to its class (`hostClassOf` drops the arity suffix; every instantiation is the same class). The standard library's `newList` is `Std.CollectionsHost::newList()` and lowers to `new ArrayList()`. The members the builder records by name lower to the `ArrayList` calls of the AST lowering: `List.count` (`size`), `List.add(v)` (`add(Object)`, the `boolean` popped), `List.add(i, v)`, `List.set(i, v)` (the old element popped), `List.removeAt(i)` (`remove(int)`, the element popped) and `List.contains`. An argument crosses the `Object` slot boxed (`lowerBoxed`); a value the erasure pass has marked (`CvErase`) already is.

An index read `xs[i]` is `get(int)` leaving an `Object`: the erasure pass wraps the read in `CvUnerase` (D931), which casts or unboxes it to the node's type, so the cast is decided from a type on a node. An index assignment `xs[i] = v` is `set(int, Object)` with the value the pass has wrapped in `CvErase`. A `String` index `s[i]` is `charAt`. `for x in xs` is an index loop reading the size at each step, each element unerased to the loop variable's type.

Maps, sets, `indexOf`/`lastIndexOf`/`remove`, other host collections and extern types, and slices stay on the AST path.

## Verification

`scripts/ci/jvm-via-tir/lists.l` (construction, mutation through every member, a `for` over `Int` and `String` lists, a `String` index) is built both ways by `jvm-via-tir-e2e.sh`; all eight functions are lowered from TIR.
