# D1525: a layout-sensitive generic type is a type of its own at an argument whose layout its runtime carrier does not tell (docs/70 phase 4c, #10207)

**Status:** accepted by the owner (2026-12-19, option A, with the three recommendations below). **Not yet a feature:** only the monomorphiser (PR 1) has landed, behind a policy flag no backend uses, so a build still prints `Box[UInt]` through an interface as before (#10207 stays open). The MSIL lowering (D1537), the JVM lowering (D1538) and the cross-package instances with T0243 (phase 5b's linkage tables) are the remaining PRs. Extends D1512 and D1520.

## Problem

`Box[UInt]` and `Box[Int]` are one CLR type `Box<int>` and one erased JVM class `Box`, so an `impl` member of `Box[T]` reached through an interface (`toString(self.value)` through `Shown`) cannot tell which it holds, and printed `3000000000` as `-1294967296` on dotnet and was refused (J0010) on the JVM. D1512 and D1520 instantiate a record-body member per owner argument, which serves a direct call only; an interface call dispatches on the runtime class and finds the one erased member. A direct and an interface call of one method must not differ. Native monomorphises every generic and is not affected.

## Decision

1. **Hybrid policy.** Under the functions-only policies a generic record or union stays one type, except that a **layout-sensitive** type at an application with a layout-divergent argument is a type of its own, an instance as native makes (`Box[UInt]`, own fields, own members, own `impl` blocks). The divergent scalars are `UInt`, `ULong`, `Char` and `Byte`, anywhere in an argument that a runtime class does not tell apart from its carrier (itself, a tuple, array, slice, nullable, host type or application holding one; an instance of a generic type is a class of its own and is not divergent).
2. **Layout-sensitive.** A generic type is sensitive when one of its members (an `impl` member included) renders a parameter-typed value with `toString` or calls one that does (`needsLayout`, D1512), or when a field, a member's signature or a member's body holds an application of a sensitive type at arguments that mention its own parameter (an erased form could not say which class it holds). Computed to a fixpoint over the bundle (`ensureLayoutTypes`). Every other generic, `Option`, `Result`, `List` and the rest, is unchanged: no size or layout change for the common case.
3. **Members and impls.** A call of a member of a type that is an instance at its owner arguments is an ordinary closed instance, and a generic `impl` whose target matches the instance is instantiated for it (`instantiateImpls`), so the instance carries its own interface implementation and dispatch by runtime class needs no tag. The record-body instances of D1512 and D1520 are subsumed for such a type and are deleted once the backends emit instance types.
4. **Across packages (interim and final).** The declaring package is the home of the instances: it emits them eagerly for every divergent argument tuple of each sensitive type, and its interface records the sensitivity bit and the instances' linkage names (docs/70 §9.5, phase 5b). Until phase 5 carries them, a consumer's use of a restored sensitive generic type at a divergent argument is a compile error (T0243, reserved for that PR and not raised before it: the consumer cannot tell a restored type is sensitive without the interface's bit, which is phase 5b's).
5. **Generic interfaces are deferred.** `Conv[UInt]` and `Conv[Int]` are one CLR and JVM interface, so a type that implements both would implement it twice. That case is the error T0244 (raised by the pass when the policy is on); a generic interface as an instance of its own is a follow-up.

## Policy flag

`monoBundleFunctionsOnlyLayout` (MSIL's and the JVM's policy with the instances on) is the new entry; every existing entry keeps the instances off, so nothing changes for a backend until it emits instance types (the MSIL and JVM lowerings are the next two PRs, then the cross-package PR).

## Verification

`tir_mono_self_test.l`: the issue's program makes `Box[UInt]` an instance with an instance member and an instance impl of `Shown` and leaves `Box[Int]` one type, under both MSIL's and the JVM's policy; a type with no layout member stays one type at a `UInt`; a wrapper holding a sensitive type is sensitive; the instances are off without the policy; two impls at `Int` and `UInt` raise T0244.
