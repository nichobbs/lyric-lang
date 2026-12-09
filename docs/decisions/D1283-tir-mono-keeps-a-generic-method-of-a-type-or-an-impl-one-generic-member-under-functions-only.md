# D1283: `Tir.Mono` keeps a generic method of a type or an `impl` one generic member under functions-only (docs/70 phase 3c part 14)

**Status:** accepted; implemented. Extends D947 (functions-only monomorphisation) and D1001.

## Context

Under `MonoFunctionsOnly` (the JVM's and MSIL's mode) a generic function that is not a member of a generic type is replaced by one instance per call site, while a member of a generic type (`ownerParamCount > 0`) stays one generic member with an erased body, because the class has one such method. A generic method of a non-generic type or `impl` (`impl Mapper for Id { func apply[T](self: in Id, x: in T): T }`) is in the same position: the JVM interface dispatches through one erased `(Object)Object` method, but `Tir.Mono` made `apply[Int]` with the `(I)I` descriptor, so the member could not be lowered from TIR ("its descriptor differs from the AST lowering's", behind about nine "a call of a function the code generator does not know: R::$impl[Int](Mapper)::map(R,U)" fallbacks).

## Decision

`isMemberFn` (a DefPath key with a `::` between the package's and the head's `[` or `(`: `Pkg::Type::name(..)`, `Pkg::Type::$impl(Iface)::name(..)`, not `Pkg::name(..)`) joins `ownerParamCount > 0` in the three places the policy is applied: the declaration is not replaced (`isReplacedFunction`), the package keeps it as one generic member with its type parameters (`monoBundle`), and a call of it is not instantiated and taints the caller as a generic type's member does (`instCallee`). Only functions-only mode changes; the full monomorphiser still instantiates such members.

## Verification

`tir_mono_self_test.l` "a generic method of a non-generic impl or record stays one generic member": both members stay generic, the package's own generic function is instantiated, one instance in all. On the JVM, `unitgeneric.l`'s `Id.apply` no longer has the `(I)I` instance: its fallback reason moves from "its descriptor differs" to "an overloaded method", the erased member's lowering (4b), pinned in `jvm-via-tir-e2e.sh`.
