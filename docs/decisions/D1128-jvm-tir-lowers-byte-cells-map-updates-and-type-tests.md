# D1128: the JVM TIR lowering lowers a `Byte` in a cell, `m[k] op= v` on a `Map`, a type-test pattern and a covariant array result

Status: accepted (docs/70 phase 4b).

- A `Byte` local that a closure captures or a call passes by reference lives in a one-element `byte[]` cell, as the other scalars do.
- `m[k] += v` (and `-=`, `*=`, `/=`, `%=`) on a `Map[K, V]`: the map and the boxed key wait in locals, the right-hand side is evaluated before the read (as every other compound update, D1129 and 4b part 8's `spillValue`), the value is read, unboxed, combined and boxed back with `put`.
- `case p is T -> ...`: the scrutinee is tested against the class of `T` (nothing to test when it already is that class), cast to it and matched by the inner pattern at the narrowed type.
- A call whose result is a `String[]` where a slice (an `Object[]`) is wanted needs no cast (JVM arrays are covariant): `Std.Environment.args` is no longer a fallback in every program. The other way round (an `Object[]` slice where a `String[]` is wanted) needs a copy and stays a fallback.

Covered by `scripts/ci/jvm-via-tir/morelower.l`, `subscript_assign_jvm_self_test.l`, `pattern_lowering_self_test.l` and `byte_arithmetic_self_test.l` under the TIR switch.
