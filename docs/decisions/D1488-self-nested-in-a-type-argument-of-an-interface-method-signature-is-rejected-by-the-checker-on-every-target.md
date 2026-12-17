# D1488 — `Self` nested in a type argument of an interface method signature is rejected by the checker on every target (T0236, #7602, #7603)

**Status:** accepted; implemented. Supersedes the "strict mode tolerates that one reason" sentence of D1440 and native's `N0006` (D-progress-1016).

## Context

An interface method such as `func snapshot(): List[Self]` has no single type on any target. Through an interface value `Self` is the interface, so the result is a mutable `List[Snapshot]`; an impl returns a list of its own type. On dotnet and the JVM the slot and the impl both return an erased list, which works only because of erasure and breaks a typed caller (#7602: a call through the slot narrows to a type the value is not, and the typed-IR lowering had to refuse it). Native rejected the shape with `N0006` (#7603), because its generics monomorphize per type argument and an interface declaration has no call site to infer one from.

## Decision

The type checker rejects `Self` nested in a type argument of an interface method's parameter or result, at any depth (`List[Self]`, `Map[String, Self]`, `Option[Self]`, a function, tuple, slice or array over `Self`, `Self?`), on every target, with **T0236**. A bare `Self` stays allowed. The check fires at the interface declaration, once, at the method's signature, for a body-less method and for a default method alike; an impl that repeats the shape adds no second report.

The shape therefore cannot reach a backend, and what existed for it is deleted: the MSIL `selfNestedReason`, `TirLowerEnv.nestedSelfMethods`, the two call refusals and the `strictTolerated` entry, and native's `N0006` (`nativeSelfShapeDiagnostics`, its panic fallback and its bridge pre-pass). `N0006` is retired. Moving the check to the interface keeps the diagnostic target-independent: a program rejected on one target is rejected on all.

## Tests

`reject/self_nested_in_type_argument` (the former `protected_iface_impl_self_type_nested_self_test.l`, expecting T0236 on dotnet and the JVM) and `typechecker_self_test.l` ("Self nested in a type argument of an interface method is T0236": result, parameter, `Option`, depth two, one report with an impl, and a bare `Self` accepted). The two native tests of the shape in `llvm_self_test_self_iface.l` are replaced by the checker coverage.
