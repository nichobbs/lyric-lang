# D1263 - The JVM TIR lowering passes the `var` field of an opaque type by reference through its accessors

**Status:** shipped

Extends D1255 and D1262 (the families of the functions strict mode refuses; by-reference places).

An `out` or `inout` argument that is a `var` field of an opaque type of the package (`bump(h.count)`, `h` a `MutableCounter`) fell back with "an out or inout field place of <type>": `lowerPlaceRef` read the receiver's layout with `recordOf`, which knows records, not opaque types, and the place reference class (`placeRefClass`) read and wrote the field with raw `getfield` and `putfield`, which the opaque class's mangled `$name` private field does not allow.

- The receiver is read with `opaqueOf` first, as `lowerFieldWith` and `lowerFieldAssign` do; an opaque type of another package keeps the fallback (its accessors are package-private).
- `placeRefClass` takes `viaAccessor`: the reference's `get()` calls `$name()` and its `set(v)` calls `$name(v)` on the opaque class (the AST lowering's `emitFieldLoadOpaqueAware` and `emitFieldStoreOpaqueAware`), and the shape key carries the flag so a record field and an opaque field of the same name get distinct classes.

`scripts/ci/jvm-via-tir/opaqueinout.l` (5 of 5 from TIR) is run against the AST path's output. `projectable_jvm_self_test.l` loses its one fallback (`__lyric_test_7`).
