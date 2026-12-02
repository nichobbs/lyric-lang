# D958 - A specialisation lowers its contract assertions, and the standard library's generics are enforced

**Status:** accepted, implemented in `Lyric.Pipeline`, `Jvm.Bridge` and `Lyric.Tir.Contracts` (docs/70 phase 3c; #9571, #9581, #9567). Supersedes the `Std.*` exemptions of D928 and D957.

## Decision

D928 (contracts of another package's generics) and D957 (generics specialised from their elaborated forms) each left the standard library's own generics out (`isStdlibOrigin`), because enforcing them broke consumers: `Std.Buffer`'s `ensures: result.length == ...` evaluated false in a consumer's specialisation (#9571), and specialising the stdlib's generics from elaborated forms threw a `TypeLoadException` on `Std.Core.Option_Some`1` (#9581). Both exemptions are gone. Three root causes:

1. **A specialisation's lowering sites came from the body's span only.** The elaborator copies each contract clause into the body as an assertion that keeps the clause's span, which lies between the signature and the body, so a check of the specialisation recorded no lowering site (a buffer's `result.length`) for it: dotnet evaluated an unlowered `.length` (false), the JVM reported J009. `recheckSpecRound` now starts the range at the function's own start (`siteSpanStart`).
2. **Generics were exported after the front's lowering.** D957's in-bundle generics came from `genericItemsOut`, captured once the front had lowered array, buffer, record and overflow operations over the type parameters, and a consumer's check of that form failed (`T0113 no member 'count' on type 'Int'`). On dotnet and the JVM they are now exported from the pre-lowering checked source, elaborated (`exportGenericsBeforeLowering`), as a function parsed from source would be; native keeps its post-lowering path (`opts.nativeIntrinsics`).
3. **The JVM collected a project package's generics from its list-typed copy.** `arrayTypesAsLists` spells `buffer[T]` as `List[T]` for the registries, and `collectStdlibGenericFuncsJvm` read generics from that copy, so mono's base declaration had no buffer in its signature (and no `Std.Collections` import to name `List`): the specialisation was never rechecked and its assertion's `.length` never lowered. The bridge now collects generics from the array-typed original (`arrayTypedOrSelf`).

Separately (#9567): the TIR contracts pass clones a postcondition per exit, and a quantifier's binders (and lambda parameters and pattern bindings) kept their local ids in every clone, so `Lyric.Tir.Verify` reported `local-defined-once` after contracts. A fresh clone now renumbers the binders it defines and renames their reads (`CCtx.renames`).

## Tests

`generic_contract_cross_package` (dotnet and JVM, `scripts/ci/test-multi-package-examples.sh`): a buffer-returning generic in a package that imports neither `Std.Collections` nor `List` (`Gc.BufLib`), and `Std.Core.unwrapOption` and `Std.Buffer.fromSlice` in a consumer (the second test fails if the standard library is exempted again). `tir_contracts_self_test.l`: a quantified postcondition cloned at two exits verifies. `run-single-file-examples.sh` (`rest_service.l`) covers #9581.
