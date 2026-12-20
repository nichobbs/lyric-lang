# D1292: `Set[T]` lowers from the typed IR on dotnet as the AST lowering's erased `HashSet<object>` (docs/70 phase 4c part 15)

**Status:** accepted; implemented. Thirty functions of the compiler's self-tests stayed on the AST path for `Set` (`newSet`, `Set.add`, `Set.contains`, `Set.count`, and a `Set` parameter or result).

## Decision

A `Set[T]` is the host `System.Collections.Generic.HashSet`1` to the typed IR. The AST lowering keeps it as `HashSet<object>` with every element boxed, and tracks `MSetOf` of the element type (a scalar keeps its type, a string or class is `object`) so signatures and `for` loops agree. `Msil.TirLower` does the same:

- `msilTyOf` maps the host type to `MSetOf(element)` through `setElemTy`; an element of any other shape (a host struct, a function value) has no MSIL type and keeps the function on the AST path.
- `newSet()` is `newobj HashSet<object>::.ctor`; `Set.count`, `add`, `contains` and `remove` cast the receiver to the erased set (`TirTokens.setCast`), box the element (`emitBoxForErased`) and call `get_Count`, `Add`, `Contains` or `Remove`. `add` and `remove` answer a `Bool`, which a statement discards. The five tokens are the code generator's own (`tokSetObj*`).
- A `for` over a set is the existing host enumerator loop; the element is unboxed to the loop variable's type.

## Verification

`scripts/ci/msil-via-tir/sets.l` (7 of 7 functions from TIR, identical output on both builds): `Set[Int]` and `Set[String]`, a repeated `add`, `contains`, `remove` with its `Bool`, `count`, and a `for` over a set.
