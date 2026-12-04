# D1022 - The JVM TIR lowering lowers the members of a generic type with `T` erased to `Object` (docs/70 phase 4b, slice 33)

**Status:** accepted and implemented for members of generic types (records, unions, protected types of type parameters); generic interfaces and generic functions that stay generic are still on the AST path.

## Context

`Tir.Mono` under the JVM policy `MonoFunctionsOnly` (D947) instantiates generic functions but keeps generic types as declared, so the methods declared in a type body such as `Box[T]` remain generic: one body, one class, `T` erased. The lowering refused a function with type parameters and a call carrying type arguments, which kept every generic member and every call of one on the AST path.

## Decision

1. **A type parameter is an `Object`** (`jvmTyOf`: `TParam(owner, index >= 0)`; the `Self` parameter of an interface, index -1, is not one), the type every generic signature erases it to. A generic member's body is lowered once with that type, and the lowering's descriptor check against the AST lowering's (D932) still guards every function.
2. **A call of a member of a generic type goes through its erased signature.** A direct call that carries type arguments is lowered when its callee is an instance method (the member of a generic type); the receiver, an `Object` on the stack for a generic application, is cast to the method's class, and an erased result read at a primitive type stays an `Object` for the erasure pass's `CvUnerase` (D931) to unbox. A *free* generic function stays a fallback: the AST path specialises it at its call sites and emits no erased method to call (found by `open_receiver_self_test.l`).
3. **A type with a value argument stays on the AST path** (`Ring[3]`, a `TLen` argument): the AST path emits one class per value, so the single class `cl.owner` names does not exist (found by `value_generic_protected_self_test.l`).
4. **Operators on a bare `T` are not lowered**: an arithmetic or comparison operator needs a primitive or `String` operand, so `T == T` and the like remain fallbacks with their own reason rather than a reference comparison.

## Tests

`scripts/ci/jvm-via-tir/generics2.l`, run both ways by `jvm-via-tir-e2e.sh` with every function lowered from TIR: `get` and `replace` of `Box[T]` called on a `Box[Int]` and a `Box[String]`, a generic free function over `Box[T]` and over a `List[T]`. The self-test sweep with the switch on found the two exclusions above.
