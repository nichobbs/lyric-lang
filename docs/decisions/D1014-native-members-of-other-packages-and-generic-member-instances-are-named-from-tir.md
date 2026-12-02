# D1014: native members of other packages' types and generic member instances are named from TIR

Status: accepted (docs/70 phase 4a, #8613; follows D923, D925).

## Decision

The strict census over the whole native sweep (#8613) showed three kinds of call a TIR caller could not resolve:

1. **A member of another package's type** (`Df.B::Counter::bump()`, `Rc.Dep::Limits::doubled(Limits)`). The member-name table was built from the unit's own declarations, so another package's members had no IR name. `tirUnitMaps` now names them through the signature table by the key's parameter count (`LlvmTir.tirKeyParamCount`), adding the receiver a protected type's member leaves implicit.
2. **A generic member instance** (`Box::echo[Int]`, `Cell::orDefault[Int]`, a method with type parameters of its own, or a method of a generic type) that no AST specialisation names: `instantiateTirFnInst` hands it to `instantiateTirMemberInst`, which lowers the instance's own TIR body once under `<pkg>.<Type>.<method>.<arity><args>` (`instantiateTirBody`). A protected type's members and a value-generic specialisation's keep their own paths (D923, D924).
3. **`Never` as an argument of an instance** (`Result[Never, String]`, `Option[Never]`): `tirInstArg` gives it the void layout `typeToN` gives it, and a conversion of a `Never`-returning function to another result type (`CvNeverFn`) is the same closure.

## Consequences

`open_receiver`, `generic_member_calls`, `type_qualified_method`, `method_generic`, `method_default_args`, `self_join`, `inout_receiver` and `native_dependency` self-tests lower fully from TIR; `assert_panics_native_tests.l` is clean. Not covered here: the range-check conversion (`CvRangeCheck`; the AST path applies no check to an inline `Int range ...`, so lowering the check changes behaviour and is left to a decision), `XPropagate` expressions, an impl member of a protected type (`Acc::$impl(Merger)::value()`), `NativeWeak`, `runCapture` in a coroutine, and `toString` of structured types.
