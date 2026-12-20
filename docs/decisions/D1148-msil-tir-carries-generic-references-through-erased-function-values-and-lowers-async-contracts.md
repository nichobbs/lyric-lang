# D1148: Closed generic classes, lists and maps cross erased function values, and async functions with contracts lower from TIR (docs/70 phase 4c, part 8, slice 5)

**Status:** accepted; implemented. Extends D979, D1087 and D977.

## Context

Function values use the AST lowering's erased `Func<object, ..., object>` ABI (D979): an argument or result is boxed to `object` and narrowed back, and the TIR lowering did so for scalars, `String`, classes, arrays and tuples only. A parameter or result that is a closed generic class (`Option[TExpr]`, `Result[V, String]`), a concrete `List[T]` or `Map[K, V]` or a host class made the whole function a fallback ("a function argument of type G...", "a function result of type CLIST[...]", about 90 functions in the compiler closure). `lowerAsyncPass` refused an `async func` with a `requires:` or `ensures:` clause ("a function with contracts", 15 functions), although the plain lowering accepts one whose clauses the elaborator has turned into asserts (D977).

## Decision

`emitBoxForErased` needs no instruction for a reference to a closed generic class, a concrete list or map or a host class. `emitUnboxFromErased` narrows them back as the AST lowering's `castObjectToMsil` does: `castclass` of the generic instance (`MCastclassGeneric`), of the closed list or map (`LoCastclass`, `DoCastclass`) and of a host class by its TypeRef (not `Object` and not a delegate type); an in-bundle generic instance addressed by name is left as it is, since it may be an erased `Box<object>` there. `lowerAsyncPass` takes the same view of contracts as `lowerTirFunctionAs`: a clause is an assert in the elaborated body, a `when:` barrier stays a fallback.

## Verification

`scripts/ci/msil-via-tir/asynccontracts.l` runs two async functions with clauses and ends with a call that violates a precondition; both builds panic with the same message and every function lowers from TIR. The compiler-closure census no longer reports the generic-reference function values.
