# D1134: Host-member calls are lowered from TIR on dotnet through a plan the AST lowering shares (docs/70 phase 4c, part 7, slice 2)

**Status:** accepted; implemented. Extends D1105 and docs/66.

## Context

A call of a member of a host (CLR) type (`Callee.Extern`) fell back with "a call of this kind". The AST lowering resolves the member from the host's reference-assembly metadata (`tryAutoFfiFromMetadata`, `tryInstanceAutoFfiFromMetadata`) and `emitResolvedAutoFfi` / `emitResolvedInstanceAutoFfi` take the arguments as pre-lowered instruction buffers, so the TIR lowering, which lowers each argument in place, could not use them.

## Decision

1. **The emission is split into a plan and its use.** `planResolvedAutoFfi` and `planResolvedInstanceAutoFfi` compute the per-argument coercions (exact, widening conversion or box) and a tail (defaults of omitted trailing parameters, the `call`, `callvirt` or `newobj`, the narrow-primitive widening and the `Char` surrogate guard) as `Msil.Lowering.HostCallPlan`; `emitResolvedAutoFfi` and `emitResolvedInstanceAutoFfi` are now `emitHostCallPlanMsil` around the plan. There is one code path, not a copy: the AST path's output is unchanged.
2. **The TIR lowering asks for a plan from the argument types** (`TirLowerEnv.hostCall`, a `HostCallQuery`: static method, instance method, constructor, instance or static property read), lowers the receiver and each argument in place, emits the plan's coercion after each and its tail after the last. The argument types are the MSIL types of the TIR expressions, which is what the AST path reads off its speculatively lowered buffers, so overload resolution is the same function (`Mdr.resolveExtern`).
3. **What a plan cannot express stays a counted fallback**, never a miscompile: a generic host method (`emitResolvedGenericAutoFfi`'s witnesses), a value-type receiver (it needs the receiver's address), a member of a generic host type, a default that needs a scratch local, a `Char` result (the surrogate guard needs the function context), fields, indexers and property writes, and a `Task` result in an async function (the AST path blocks on it). docs/66 gaps 1b, 2 and 3 are unchanged by this: the plan resolves what `argTyToSig` can describe.

## Verification

`scripts/ci/msil-via-tir/hostcalls.l` (`Math.Max`, `Math.Abs`, `StringBuilder.new`, `Append`, `ToString`, `Length`, `Path.GetFileName`) lowers every function from TIR with output identical to the AST build; `externtypes.l` keeps its value-type-receiver read (`DateTime.Year`) as the one expected fallback.
