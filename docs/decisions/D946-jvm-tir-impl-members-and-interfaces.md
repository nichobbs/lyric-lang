# D946: `impl` members and non-generic interface calls are lowered from TIR on the JVM (docs/70 phase 4b, slice 14)

Status: accepted; shipped. Slice 14 of the plan of D930.

## Decision

An `impl Iface for T { ... }` member is an instance method of `T`'s class, as a record-body method is (D945), and its TIR key is `Pkg::T::$impl(Iface)::name(P1,P2)`: `tirMethodKey` reads it (`isImpl`) and `tirTryMethod` lowers it through `lowerTirFunctionAs(..., isMethod = true)`. The seam is `tirOrAstImplMethod`, applied to the lowered member before the bridge the code generator derives from it (`implBridgeJvm`), so the bridge is built from the same descriptor on both paths. An `impl` of an extern interface (its descriptor comes from class metadata), an `impl` whose target is not a type of the package, and a generic `impl` stay on the AST path.

A value of an interface type is an `Object` reference of the interface class: `TirLookups.isInterface` (the file's `IInterface` items) lets `jvmTyOf` map a non-generic interface to its class, and `CvUpcast` (a value used as an interface it implements) is the same reference. `Callee.Interface` lowers to `invokeinterface` on the interface class, linked through the `<interface class>#<method>` registry entry (`isIface`); the argument count of the instruction is the slot count of the receiver and arguments. A call through a generic interface falls back.

The code generator's `<class>#<method>` registry holds one signature per name, so two members of the unit that share `Pkg::Owner::name` (a record-body method and an `impl` member, or the members of two `impl`s) are recorded in `TirLowerEnv.dupMethods`, and a call of that name is not linked from TIR.

## Verification

`scripts/ci/jvm-via-tir/impls.l` (two `impl`s of one interface, a member calling a sibling, a function taking interface-typed parameters, an upcast at a call) is built both ways by `jvm-via-tir-e2e.sh`; all six functions are lowered from TIR. The JVM self-test sweep with the switch on and off gives identical pass counts.

## A `Unit` value in an erased slot

Lowering `impl` members brought `return Ok(())` into the TIR path, which exposed a bug of the erasure lowering (D931): a `Unit` value pushes nothing, so `CvErase` of one left the constructor without its argument (a stackmap underflow). `CvErase` of a `Unit` value now stores `null`, as the AST lowering does, and `CvUnerase` of one pops the stored reference. `scripts/ci/jvm-via-tir/unitok.l` pins it.

## Implicit receivers

An `impl` member written without a `self` parameter (`func base(): Int`) has the receiver as the first parameter of its TIR declaration and as the first argument of every call, but its key spells no parameter for it. A call is linked by the registry's descriptor arity (the receiver plus the descriptor's parameters), not by the key's. `scripts/ci/jvm-via-tir/shadows.l` pins the bare call a sibling method shadows (#9577), which stays on the AST path.
