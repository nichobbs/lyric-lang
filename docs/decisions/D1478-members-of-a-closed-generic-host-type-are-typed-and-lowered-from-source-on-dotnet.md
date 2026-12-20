# D1478 - Members of a closed generic host type are typed and lowered from source on dotnet (docs/70 phase 4c part 31)

**Status:** accepted; implemented. Closes #10114 for instance members. Extends D1465 (a generic host type is `object` in Lyric signatures; the closed struct lives in a host call's plan) and D1259 (a value-type receiver is passed by address).

## Context

`pair.Item1` on a `ValueTuple[Int, Int]`, `kv.Key` on a `KeyValuePair`, `task.Result` on a `ValueTask` and `p.Equals(q)` reached the AST lowering, which reports T0121 for them. The checker types them (it reads the host's metadata through the bridge), but two gaps kept the typed IR from lowering them: an `extern type` that spells its own instantiation in brackets (`"System.Threading.Tasks.ValueTask`1[System.Int32]"`) was typed with no type arguments, so a member whose type is a type parameter (`Result`) had no type; and `lowerHostCall` refused every member of a generic host type.

## Decision

- **Checker.** `externMemberResult` resolves the member on the open type named before the brackets and substitutes the arguments written in them (`bracketedExternArgs`: a host primitive is the Lyric primitive, any other the `extern type` bound to it; a nested instantiation or an unbound host type leaves the member unchecked, as before). The TIR builder reads the members of such a host under the arity-suffixed name (`hostWithArity`).
- **Lowering.** `HostCallQuery` carries the owner's type arguments. For an instance field, property getter or method of a closed generic owner, `hostGenericMemberPlanMsil` resolves the member on the open type (argument-scored, then by name and arity), keeps its signature open (`!0`), and emits `ldfld`, `call` (struct) or `callvirt` (class) through a MemberRef whose parent is the closed TypeSpec, the shape of `emitGenericExternMember`. The stack types are the signature with the arguments substituted. The receiver is held as `object` (D1465): the plan names the closed type's token, and the lowering casts a class to it or unboxes a struct into a typed temporary whose address the call takes (`HostCallPlan.recvTypeTok`, `recvLocalTy`). A member that is itself generic, has default arguments, or whose argument needs a conversion declines, and the function falls back (or fails the build under strict mode) with the existing reason.
- **Not covered.** Constructors and static members of a closed generic host type (`Vt[Int].new(42)`, docs/48 Q48-001), a `constrained.` prefix for interface members, and a parameter of the declaring type nested below another generic (`Func<T, U>` arguments) stay refused; they are separate shapes of the same plan.

## Verification

`scripts/ci/msil-via-tir-hostgeneric` (a project: a single-file build keeps the AST lowering's diagnostics, which are dropped only for a package that skips AST mono) builds under `LYRIC_MSIL_TIR_STRICT=1`, prints the values of `Item1`, `Item2`, `Equals`, `Key`, `Value` and `Result`, and passes `ilverify`; `msil-via-tir-e2e.sh` runs it. `typechecker_self_test` types a member of a generic extern type and of a bracketed instantiation with the receiver's arguments substituted.
