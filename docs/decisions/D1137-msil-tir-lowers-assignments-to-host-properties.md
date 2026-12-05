# D1137: Assignments to host properties are lowered from TIR on dotnet through the same plan (docs/70 phase 4c, part 7, slice 5)

**Status:** accepted; implemented. Extends D1134.

## Context

`recv.Prop = v` and `Alias.Prop = v` reach TIR as a call of the host member with kind `HMPropertySet` (the receiver and the value as arguments). The AST lowering resolves `set_<Prop>` against the property's own type, adapts the value (`externSetterCoercion`) and calls it (`emitExternSetterCallMsil`); the TIR lowering counted the call as a fallback.

## Decision

`emitExternSetterCallMsil` is split into `externSetterPlanMsil`, which returns the coercion of the value and the call as a `HostCallPlan` (or the diagnostic the AST lowering panics with), and the emission around it; `hostSetterPlanMsil` resolves the setter for the TIR lowering exactly as `emitExternPropertySetMsil` does (the getter gives the property's type, `resolveExternSetterMsil` the setter). `HostCallQuery.kind` 5 and 6 are the instance and static assignments. A value-type receiver, a compound assignment (the builder expands it into a read and a write) and a setter the plan cannot express (`argCoercionInsns` and the cast fallback cover it) stay counted fallbacks.

## Verification

`scripts/ci/msil-via-tir/hostcalls.l` assigns `StringBuilder.Length` and the static `Environment.ExitCode` and reads them back; all eight functions lower from TIR with output identical to the AST build.
