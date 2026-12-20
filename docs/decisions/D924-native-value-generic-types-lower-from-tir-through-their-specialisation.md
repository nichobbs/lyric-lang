# D924: value-generic types lower from TIR on native through their specialisation, and every member of an instance is instantiated

Status: accepted (docs/70 phase 4a, #9640; D469 option B).

## Context

A value-generic type (`protected type Ring[N: Nat]`, `ref record Ints[N: Nat]`) is specialised whole per length by the AST path before the code generator sees it (D169): `Ring[3]` becomes the non-generic `Ring__V3`, a generic over its type parameters only when it has some (`Slots[T, N]` is `Slots__V2[T]`). The TIR keeps value generics generic (D469) and `Tir.Mono` makes an instance `Pkg::Ring[3]` with `TLen` arguments. The native lowering knew no `Ring` generic (`genericRecordDefs` holds `Slots__V2`, not `Slots`), so every local, construction and member of such an instance fell back to the AST lowering (`value_generic_protected_self_test.l`: 26 functions with no TIR body, nine locals and signatures).

The AST path also gives a specialisation all its members; `Tir.Mono` instantiates a member only where it is called, so `Ring__V2.length.__inner` had no TIR body to lower when nothing called `length`.

## Decision

1. **Naming.** An instance with `TLen` arguments is the specialisation `valueRecordSpecName(name, lengths)` over its remaining type arguments. `registerTirInstances` registers its layout (`recs` or, for a protected type, `protRecs`) from `recordDefs` (no type arguments left) or `genericRecordDefs` (some left). `registerTirInstanceFns` names a member instance of a specialisation with no type arguments left by the specialisation's own wrapper or method signature (`Pkg.Ring__V3.push`) and registers its body under the AST path's names for it (`Ring__V3.push.__inner` for a protected member, `Ints__V3.sum` for a record method), so `tirTry` lowers the AST function from the instance's TIR. A member of a specialisation that still has type arguments (`Slots__V2[String]`) goes through D923's `instantiateTirProtectedMember` with the specialisation as the owner.
2. **`Tir.Mono` instantiates every non-generic member of an instance with a length argument** (`instantiateValueMembers`, in the impl fixpoint), at the instance's arguments. This matches the AST path (the declaration is specialised whole) and gives each wrapper its inner function. It applies only to types with a value parameter; a generic type without one still instantiates members on demand.
3. `LYRIC_NATIVE_TIR_TRACE` names the refusing check of an instance (D923).

## Consequences

**Pass-output change.** `Tir.Mono`'s output under the full policy (`pipeMonoTir`, used by native and by the monomorphisation census) grows by the unused members of value-generic instances. The step is gated: `instantiateValueMembers` returns at once under `MonoFunctionsOnly` (`pipeMonoTirFunctionsOnly`, the JVM's policy, which keeps generic types as declared and erases value parameters, D173), so the JVM's mono output is unchanged; a backend that adopts the full policy sees the extra instances and ignores them unless a call names them. `tir_mono_self_test.l` pins the member rule, and `scripts/ci/jvm-via-tir-e2e.sh` is the JVM check. Value-generic records and unions are named by the same rule; their remaining fallbacks are tracked on #8613.
