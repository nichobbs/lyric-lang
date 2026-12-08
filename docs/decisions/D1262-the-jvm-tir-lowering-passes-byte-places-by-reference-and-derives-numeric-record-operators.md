# D1262 - The JVM TIR lowering passes `Byte` places by reference and derives the operators of numeric records

**Status:** shipped

Extends D1255 (the families of the 67 functions strict mode refuses).

- **`Byte` places.** An `out` or `inout` parameter or argument of type `Byte` (D1255: 4 functions and 2 arguments) fell back because `refKindOf` knew no `Lyric$Ref$B`. The interface exists (the code generator emits all nine kinds) and `get()` returns the signed byte, so a read of a `Byte` place masks it to the canonical unsigned `Int` as every other `Byte` read does (`emitRefParamGet`); a write passes the canonical value to `set(B)`, which truncates. Locals in cells, parameters passed on and record fields go through the same paths as the other kinds.
- **Operators on a homogeneous numeric record.** `@derive(Add, Sub)` (and `Mul`) on a record whose fields are all `Int`, `Long`, `Float` or `Double` makes `a + b` component-wise. The TIR carries the operator as the intrinsic on two record operands, which `lowerBinary` and `lowerCompoundOp` refused ("an operator on a type parameter", D1255: 8 functions, here the instances of a generic bounded by `Add` at a record). Each field is computed with the field's own checked operator into a local, then the record is constructed in the layout's order (a checked operator branches, and a branch cannot meet an uninitialised `new`). A record with another field type, or an applied one, keeps the fallback.

`scripts/ci/jvm-via-tir/byrefbyte.l` (4 of 4 from TIR; 1 of 4 before) and `derivedops.l` (3 of 3; 0 of 3 before) are run against the AST path's output. `inout_aliasing_self_test.l`, `inout_array_element_self_test.l` and `bounded_generic_ops_self_test.l` lose those fallbacks and pass on the JVM.
