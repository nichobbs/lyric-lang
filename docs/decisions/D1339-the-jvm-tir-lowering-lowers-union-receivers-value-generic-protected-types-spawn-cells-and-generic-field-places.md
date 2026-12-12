# D1339: the JVM TIR lowering lowers union receivers, protected types over a type and a value, spawn cells and generic record field places (docs/70 phase 4b part 18)

**Status:** accepted; implemented. Extends D1308 (strict by default, the tolerated set), D1327 and D1338 (4b part 17); closes #9917 and #9918.

## Problem

Four families of `strictTolerated` stayed on the AST path:

- `a receiver of <Union>`: a method of a union's `impl`, or a default method it inherits, called on a union value. The code generator emits a union's base as an interface, the call is `invokeinterface` on it, and `lowerCall` knew only records as receivers of an instance callee.
- `a receiver of a type with a value argument`: `Slots[String, 2]`, a protected type with a type parameter beside the value parameter. The AST path names its class by the one value (`Slots__V2`) whatever the type argument; `valueClassOf` handled only a type with exactly one argument.
- `a local captured by reference that has no cell`: a `var` declared inside a `spawn` operand and written by a closure in it. The operand is lowered in its own context, which never recorded its by-reference locals, so the local had no cell.
- `an out or inout argument that is a field of a generic or unknown record`: `bump(box.v)` for `Box[Int]`. The field holds the erased `Object` while the callee takes `Lyric$Ref$I`.

## Decision

- A receiver whose type is a union of the unit is the union's base class on the stack (an `Object`, cast to the base, once the union has type arguments). The method's owner must be that base, else the fallback keeps its reason. A callee the registry marks as an interface's is called with `invokeinterface`.
- `valueClassOf` accepts any argument list with exactly one value argument for a type that is not a declared record: the class is `<Type>__V<n>`, the type arguments erased in its members.
- The `spawn` operand's context takes `byRefLocalsOf(operand)` as cells, as a lambda's body does.
- A field of an applied generic record that holds the erased `Object` is passed by reference through a place class with `erasedField`: it reads with `getfield ... Object` and unboxes (or casts) to the place's type, and writes by boxing; when the callee's parameter is itself the erased `Ref$L` the value is stored as it is. The record is cast to its class before the reference is made.
- `a captured out or inout parameter` is dropped from the set: the checker refuses that capture (T0087), and the census of main no longer shows it. `a String operator with an operand of type String?` lowers `+` through `String.valueOf(Object)` so an absent operand is the text `null`, as on the AST path.
- A rejected type mismatch now names both types (`... is not the destination's: A for B`) so a census names the families of #9921.

## Verification

Fixtures in `scripts/ci/jvm-via-tir/` run by `scripts/ci/jvm-via-tir-e2e.sh`, each with output identical to the AST path's: `unionrecv.l`, `valueprotected.l`, `spawncell.l`, `genericfield.l`, `nullablestring.l`. The compiler self-tests `generic_interface`, `value_generic_protected`, `nested_lambda_var_capture`, `protected_byref` and `generic_member_calls` lose these fallbacks on the JVM and pass.
