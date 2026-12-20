# D1299: a closed generic interface and a method of a generic type lower from the typed IR on dotnet (docs/70 phase 4c part 16)

**Status:** accepted; implemented. From the 4c part 15 inventory (#8613): `generic interfaces and $impl members of generic targets`.

## Decision

A generic interface is a reified CLR generic interface (`Holder`1<T>`, #7791), and a closed use of it (`Holder[Int]`) is a TypeSpec. The typed-IR lowering gave every function that mentioned one no MSIL type, so each stayed on the AST path. Three things lower now:

1. **The type.** `TirLowerEnv.genericIfaces` holds each generic interface of the unit (class and arity); `Holder[Int]` is `MGenericInstByName("Pkg.Holder`1", [int])`, the form generic records and unions of the build take. An upcast to it keeps the reference.
2. **A call through it, and a call of a method of a generic type.** `TirLowerEnv.genericMethods` holds, by method symbol, the open (VAR-form) parameter and result types the AST lowering registered for the method of a generic interface, a generic record's own method, or an `impl` member of a generic target. A call lowers the receiver and the arguments, checks each against the open parameter type at the type's arguments (the call's own for an interface call, the receiver type's for a direct call), and emits `MCallvirtGeneric`: a `callvirt` of a MemberRef parented at the closed instantiation (ECMA-335 III.4.21), as the AST lowering's `lowerGenericRecvCallMsil`. A method with an `out`/`inout` parameter, a `Self` result, a name declared twice in the impls of one target, or a type parameter of its own stays on the AST path.
3. **The impl members.** `tirImplMethodKey` no longer rejects `impl Holder[Int] for IntBox` (a closed generic interface on a non-generic target), so those members lower with the AST lowering's header like any impl member. The members of an `impl` of a generic target and the bodies of a generic record's methods remain the AST lowering's (`generics.count > 0` in `tirTryRecordMethodMsil`): the open `TParam` to `!n` mapping a body over the type's parameters needs is the next slice.

## What is not done

An interface method with type parameters of its own (`Echo.id[U]`) and an `impl` member with them (`Label.id`) need a MethodSpec, not a TypeSpec member; an `impl` of a non-generic union (`impl Sized for Shape`) has no callee registration yet. Each stays a counted fallback.

## Verification

`scripts/ci/msil-via-tir/generic_ifaces.l` (11 of 13 functions from TIR, the other two the AST monomorphiser's copies of `readAny`; identical output on both builds). `generic_interface_self_test.l` passes with the switch on and off (13 of 13); its census moves from 6 to 40 of 49 lowered.
