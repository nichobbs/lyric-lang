# D1163: an `@externTarget` stub on dotnet is emitted from its TIR types (docs/70 phase 4c, part 9, slice 1)

**Status:** accepted; implemented. Extends D1095, D1097 and D122.

## Context

An `@externTarget("Type.Member")` function has no body: the code generator emits it as a call of the host member, with the
parameter and result types of the Lyric function mapped to the member's signature (the closed delegate types, the closed
generic instantiations of a bracket-suffixed extern alias, the `Option[T]` and async result conventions). Part 8 counted the
257 such stubs as `no body` fallbacks and kept the AST (`FunctionDecl`, `TypeExpr`) front half in `emitExternTargetBody`,
the one place the TIR lowering could not replace before the AST lowering is deleted (docs/70 section 13, the critical path
to deletion).

## Decision

`emitExternTargetBody` is split in two. The emission over a resolved host member reads one record, `ExternStub` (the name
and span for messages, `isAsync`, the target and hint, the by-reference flags, the type each parameter of the wrapper's own
MethodDef declares, the MemberRef-side parameter and result types and the FFI result type), and `emitGenericExternMember`,
`emitGenericMethodExternCall` and `emitGenericAsyncMethodExternCall` take it instead of the `FunctionDecl`: one shared body,
no copy. Two front halves fill it: the AST one (unchanged: the delegate masks, named delegates, `ValueTask` and bracket
generic instantiation) and a TIR one, `externStubOfTirMsil`, which reads `TFnDecl.externTarget`, `externHint` (D1095, D1097)
and the TIR parameter and result types through `Msil.TirLower.msilTyOf`.

With the TIR lowering requested the stub is built both ways and the TIR one is emitted when the two agree in every field the
emission reads; otherwise the AST one is emitted and the function is counted with its reason. A TIR stub is refused, and the
function stays on the AST front half, for a function-typed parameter, a generic stub and a type with no MSIL type; a
nullable reference result disagrees (the AST header declares it `object`, the TIR types give `String`) until headers are
built from TIR types. The census counts a stub in the unit it is declared in, no longer as `no body`; `tirTryMsil` leaves
extern stubs to this path. `Msil.TirLower.tirFindFunction` is the lookup `tirTryFunction` already did, extracted.

The agreement check is the migration's safety net: it proves on the real corpus that the TIR types carry what the AST
front half derives, and when the AST lowering is deleted the AST front half and the check go with it, leaving the TIR
stub as the only one. The delegate-mask, named-delegate and `ValueTask` parameter mapping and the generic extern members of
closed generic host types are the next ports (they are the function-typed and generic refusals above).

## Verification

`scripts/ci/msil-via-tir/externstubs.l` (static, instance, constructor, `Unit` result, overloaded member: 8 of 8 lowered,
output identical to the AST build), `externstubs_nullable.l` (the counted nullable fallback), `hostiter.l` now lowers every
function. With the TIR lowering off the DLLs of lyric-stdlib, lyric-web, lyric-db, lyric-grpc and lyric-mail are
byte-identical before and after the refactor.
