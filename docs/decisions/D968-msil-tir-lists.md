# D968: the MSIL TIR lowering covers host `List[T]` values (docs/70 phase 4c)

Status: accepted; shipped. Slice 11 of the plan of D961.

## Decision

`List[T]` is the host type `System.Collections.Generic.List`1` with one type argument in the TIR, and its MSIL type is `MConcreteList(T)` when `T` has an MSIL type that is not `Unit` (a `Unit` element stays on the AST path, which keeps it as a value, D271). The operations are the `MListOp` instructions the AST lowering emits (`LoCtor`, `LoAdd`, `LoGetItem`, `LoSetItem`, `LoGetCount`, `LoContains`, `LoRemoveAt`, `LoInsert`): `newList()` (the call of `Std.CollectionsHost::newList` with no arguments, typed by the node), a list literal (the constructor, then `dup`, the element and `Add` for each), the builtins `List.count`, `List.add` (two arguments appends, three insert), `List.set`, `List.contains` and `List.removeAt`, an `Int` index (`XIndex` of kind `IkList`) and `for x in list`, which reads the list once into a local and the element at each index. Every element value, loop variable and element read must have the list's element type, or the function is a fallback. The element is never boxed, because the list is a closed `List<T>` whose operations take `T`.

## Verification

`scripts/ci/msil-via-tir/lists.l` (lists of `Int`, `String` and a record, every operation above), run both ways by `msil-via-tir-e2e.sh`: every function lowers from TIR and the output equals the AST build's.
