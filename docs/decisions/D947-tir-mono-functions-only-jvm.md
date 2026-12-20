# D947: `Tir.Mono` under the JVM policy, and generic functions lowered from TIR on the JVM (docs/70 phase 4b, slice 15)

Status: accepted; shipped for generic free functions called with closed type arguments. Slice 15 of the plan of D930, item 5.

## Decision

`Lyric.Tir.Mono` gets a policy (agreed with 3c part 5): `monoBundle` is `MonoAll` (every generic is replaced by instances, native's), and `monoBundleFunctionsOnly` is the JVM's. Under `MonoFunctionsOnly` (`MCtx.functionsOnly`):

- a generic function that is not a member of a generic type is replaced by its instances, as before;
- generic records, unions and interfaces, their members, the generic `impl`s over them and the cases of a generic union stay as declared, and an application such as `Option[Int]` stays an application (`instType` answers `None`, so `iTy`, field and constructor symbols, patterns, interface calls and interface-method instantiation leave it as written). A JVM generic type is one class with erased slots, which `Tir.Erase` (D931) marks;
- a member of a generic type is one generic member (typeParams and `ownerParamCount` kept), and a call of it, or a call whose type arguments mention the caller's own parameters, stays generic; the caller is marked tainted, as a call of a generic with no declaration in the bundle is, so the verifier tolerates it;
- generic interface methods are still instantiated per call and impl (D901, `implMethodInsts` is policy-independent), but generic impls are not instantiated.

The JVM pipeline (`jvmTirUnits`) runs it after the contracts pass and before `Tir.Erase`, and merges the instances package into the unit, so an instance is lowered and called like a function of the package. The AST lowering names an instance `base__A__B` (`Lyric.Mono.specFuncName`) where TIR keys it `base[A,B](..)`: `astInstanceName` maps the one to the other for primitives and package types (a key whose argument is itself applied, a tuple or nullable is not mangled and finds no AST function, so it stays on the AST path), and `tirTopLevelFn` applies it, so the seam, the callee table and calls between lowered and AST-lowered functions agree.

A generic body (a member of a generic type, or a function the bundle could not instantiate) is not lowered from TIR yet: it falls back. That, closures, generic types in lowered bodies and the generic-record slice are the next entries.

## Verification

`scripts/ci/jvm-via-tir/generics.l` (one generic function at two types, a generic called from a non-generic body, instances calling instances) is built both ways by `jvm-via-tir-e2e.sh`. The JVM self-test sweep with the switch on and off gives identical pass counts.
