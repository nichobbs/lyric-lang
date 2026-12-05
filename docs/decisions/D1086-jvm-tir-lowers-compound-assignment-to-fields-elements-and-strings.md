# D1086: the JVM TIR lowering lowers compound assignment to a field, an array element and a `String`

Status: accepted (docs/70 phase 4b, part 7; #8613). Extends D1085.

## Decision

`x op= v` on a record field, on an element of a typed primitive array, and `s += t` on a `String` (a local or a field) lower from TIR. One routine (`lowerCompoundOp`) applies the operator with the current value of the place on the stack: the checked arithmetic of the operand's kind (D163), or `String.concat` for `+=` on a `String`. A field is read with `dup` of the receiver, `getfield`, the operator and `putfield`, so the receiver is evaluated once; an array element holds the array and its checked index (D1085) in locals and loads both again for the load and the store, so the index expression is evaluated once and before the check. A `Byte` element (masked on every read, docs/59), an element of an `ArrayList`-form array and a field whose layout type is not its type stay on the AST path.

The fixture `scripts/ci/jvm-via-tir/compound.l` runs through both paths in `jvm-via-tir-e2e.sh`: `Int`, `Long` and `String` fields, an array element at a variable index, and a `String` local.
