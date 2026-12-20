# A list, slice or array literal holds its elements at the literal's element type (D1005)

The TIR builder converted the elements of a `List` literal only for a range element type, so `[5000000000, 1]` as a `slice[Long]` held an `Int` `1`, which the JVM lowering of TIR (phase 4b) refused. Every element is now converted to the literal's element type (`literalElems`): an integer literal retyped, other values widened or range-checked. Covered by `tir_build_self_test.l`.
