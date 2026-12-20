# D1440 - MSIL calls and lowers the members of an `impl` block of a protected type from the typed IR (docs/70 phase 4c part 25)

**Status:** accepted; implemented.

## Decision

`mergeProtectedImpls` moves each method of an `impl Iface for P` block, where `P` is a non-generic protected type, into `P` as an entry, so the AST lowering registers it under `<package>.<P>/<name>` like any entry. The typed IR keeps it as an `impl` member (D1408 gives it the type's `invariant:` clauses). Two seams on MSIL did not know that:

- **The call.** `tirEnvMsil` registered a callee for the members of an `impl` of a record or a union only, so `t.bump(2)` on the concrete protected type was "a call of a function the code generator does not know" and the caller stayed on the AST path (six test files of the census: `protected_iface_impl*`, `protected_byref`, `member_local_shadow`). The classes of the non-generic protected types are now recorded when they are registered (`CodegenCtx.protectedClasses`), and their `impl` members are registered as instance callees under the same key. A member whose signature has a list, map or generic type is left out: it may have that type from a `Self` nested in a type argument, which the slot erases (below).
- **The member.** `tirTryProtectedMember` looked only for a member declared in the type's body, so the moved entry stayed `no TIR body`. It now falls back to the `impl` member of that name and arity and lowers it as a locked entry with the type's barriers and invariant re-check, as for any entry (D1392).

`Self` nested in a type argument of an interface method (`func snapshot(): List[Self]`) is erased to `object` in the slot, while the value an `impl` returns is a `List` of the target. A caller on the typed IR narrows the slot's result to `List[Snapshot]` and the cast fails at run time (`protected_iface_impl_self_type_nested`, #7602). `TirLowerEnv.nestedSelfMethods` records such interface methods and a call through the slot is refused, so the caller keeps the AST lowering's handling until #7602 is fixed. Strict mode tolerates that one reason (`strictTolerated`), tied to #7602.

## Verification

`scripts/ci/msil-via-tir/protected_impl_calls.l` (4 of 4 from TIR: the concrete call, the call through the interface, both `impl` members). `protected_iface_impl`, `protected_iface_impl_contracts`, `protected_iface_impl_self_type`, `protected_byref` and `member_local_shadow` build and pass under `LYRIC_MSIL_TIR_STRICT=1`.
