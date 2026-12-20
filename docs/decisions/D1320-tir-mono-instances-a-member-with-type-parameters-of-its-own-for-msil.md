# D1320: `Tir.Mono` makes an instance of a member with type parameters of its own for MSIL (docs/70 phase 4c part 17)

**Status:** accepted; implemented. Extends D1283 (a generic member stays one erased member under functions-only) and D1302.

## Problem

`Box[T].mapTo[U](self, f: (T) -> U): Box[U]` is one member of the class `Box`1`. Erasing `U` to `object` cannot work on MSIL when `U` appears inside a reified generic type: `Box[U]` at `U = String` is `Box`1<string>`, not `Box`1<object>`. A method with its own type parameters (MVAR) is not buildable (docs/43 Q-GEN-002), so the call had no TIR lowering: "a call of a generic function".

## Decision

A new functions-only mode (`monoBundleFunctionsOnlyOwnParams`, `pipeMonoTirOwnParams`; MSIL's bridge uses it, the JVM keeps D1283/D1302) instantiates a call of a member that has type parameters beside its owner's (a `typeParams` count past `ownerParamCount`, or any parameter for a member of a non-generic type or `impl`) when every owner and own argument is closed. The instance is a static function in `__TirInstances` (the D1283 shape): the receiver is its first parameter, the owner's parameters and the member's are substituted, and the call is rewritten to it. The generic member itself stays for interface dispatch and for callers on the AST path; its erased body cannot be lowered from TIR, so `strictTolerated` names the reason "a generic function" (tracked in #9923).

## Verification

`tir_mono_self_test.l`: one instance of `mapTo` at `Int`/`String` under the new mode and none under the JVM policy. `scripts/ci/msil-via-tir/own_params.l`: 6 of 8 functions from TIR, the two erased members as the expected fallbacks, output identical to the AST build.
