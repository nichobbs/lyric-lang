# D1193 - JVM TIR lowers `Unit` parameters, generic methods through an interface and typed arrays in generic records

**Status:** shipped

Three groups of the JVM fallback report, each lowered the way the AST lowering does it so the two paths interoperate:

- **A `Unit` parameter and argument** (D271: `Unit` is an ordinary value, an `Object` holding `null` in a slot). A `func f(u: in Unit)` has an `Object` in its descriptor, the parameter has a slot and no value to read (`LCtx.unitLocals`), and a `Unit` argument is evaluated for its effects and then `aconst_null` (`adaptTo`). An `out` or `inout` `Unit` parameter keeps the fallback.
- **A generic method called through an interface** (`m.apply(5)` over `func apply[T](self: in Self, x: in T): T`): the call is the interface method's `invokeinterface` with the erased descriptor the code generator registered; the erasure pass marks the argument and result crossings of `T`. The `impl` of such a method has no TIR body (the builder does not produce one for a method with its own type parameters) and stays on the AST path.
- **A typed primitive array read from a generic record's `Object` field** (`Box[array[2, Int]].v[1]`): the slot holds the `int[]` itself, so the read is a `getfield` of `Object` and a `checkcast` to the array type, where it used to fall back.

Pinned by `scripts/ci/jvm-via-tir/unitgeneric.l` in `jvm-via-tir-e2e.sh` (4 of 5 functions from TIR; the generic `impl` method is the pinned fallback: when the builder produces its body, the fixture becomes a `check_fixture`).
