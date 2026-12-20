# D1140: Reads of static host constants and fields and of public instance fields are lowered from TIR on dotnet (docs/70 phase 4c, part 8, slice 1)

**Status:** accepted; implemented. Extends D1134.

## Context

`Alias.Member` and `recv.field` over a host type reach TIR as a call of the host member with kind `HMFieldGet` (the builder chooses it when the host metadata gives the member a field, not a getter). The AST lowering reads a static member through `tryExternStaticMemberReadMsil`: a property getter (`get_<Member>`), a literal constant inlined from the metadata's Constant table, or a static field (`ldsfld`). It reads an instance member through its getter only: a public instance field of a host type is a build failure there. The TIR lowering counted every `HMFieldGet` as a fallback.

## Decision

`HostCallQuery.kind` 7 is a read of a static property, constant or field, planned by `tryExternStaticMemberReadMsil` itself (it now takes an `Option[FuncCtx]`; the AST call site passes its own context, the plan none), so the two lowerings share one resolution and the plan carries the same instructions. A `Char` result is declined, as every plan without a function context declines it (the surrogate guard needs one).

`HostCallQuery.kind` 8 is a read of a public instance field with the receiver on the stack: an `ldfld` of a MemberRef whose parent is the host type's TypeRef and whose signature is the field's own type, read from the host's metadata (`Mdr.findFieldExtern`). The AST lowering has no counterpart (it fails the build), so this is the one resolution; the TIR lowering is the specification here, and `hostFieldReadPlanMsil` documents it. A literal field or a static one under kind 8 is declined.

## Verification

`scripts/ci/msil-via-tir/hostfields.l` reads `Int32.MaxValue`, `Int64.MinValue` and `Math.PI` (constants) and `String.Empty` (a static field); all functions lower from TIR with output identical to the AST build.
