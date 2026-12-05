# D1115: the JVM TIR lowering lowers compound assignment to a list element and `indexOf`

Status: accepted (docs/70 phase 4b).

`xs[i] += v` (and `-=`, `*=`, `/=`, `%=`) on a `List` now lowers from TIR: the list and the index wait in locals, the element is read with `get`, unboxed, combined with the value by the operator the other compound assignments use (the overflow check of a number, the concatenation of a `String`) and written back boxed with `set`. `List.indexOf` and `List.lastIndexOf` are `ArrayList.indexOf` and `lastIndexOf` on the boxed element, as the AST lowering has them. A `Byte` or `Unit` element keeps the fallback. A `Long` array index (the AST lowering narrows it with `l2i`, wrapping silently) and a `for` over a `String` are left on the AST path until their semantics are pinned.
