# D1164: the TIR front half of an `@externTarget` stub covers function-typed parameters, closed generic host types and nullable results (docs/70 phase 4c, part 9, slice 2)

**Status:** accepted; implemented. Extends D1163, D122 and D113.

## Context

D1163 emitted a stub from its TIR types when they were plain scalars, records and the like. The three shapes it left on the
AST front half are the ones that read the member's metadata: a function-typed parameter (the typed `Func`/`Action` or the
named delegate the member's signature asks for, with the type arguments the generic declaring type erases to `object`), a
bracket-suffixed extern alias (`List`1[System.String]`), whose real closed `GENERICINST` the MemberRef needs where the general
mapping erases it to `object`, and a nullable result, which the wrapper's header (still the AST lowering's) declares `object`.

## Decision

The delegate resolution (`externDelegateSlotMsil`, the overload scoring that picks the member by the parameter whose delegate
takes `nparams` arguments, the erasure decision `externGenericReifiedMsil`) reads one record, `ExternSigInfo`: the target and
hint, the parameter count, which parameters are function-typed and their arity, the type the general mapping gives each
parameter, the first parameter's and the result's types. The AST front half builds it from the annotations and type
expressions (`externSigInfoOfDecl`, with the type mappings read on demand so building it interns nothing), the TIR front half
from the TIR types (`externStubOfTirMsil`); the header builders keep calling the `FunctionDecl` wrappers. The two tails that
turn a CLR name into a type are shared, not copied: `bracketGenericInstOfFqnMsil` (the closed `GENERICINST`, from a TIR
`HostTypeRef` name or an extern alias's) and `valueTaskTypeOfFqnMsil` (a `ValueTask<T>` result).

The TIR front half now builds a function-typed parameter (named delegate, or `Func`/`Action` with the erased mask, over the
TIR parameter and result types), a bracket-suffixed alias parameter or result, a `ValueTask<T>` result and a nullable result
(`object` in the header, the member's own type in `ffiRetTy`). A generic stub, an `async` function-typed parameter and a type
with no MSIL type stay on the AST front half. The agreement check of D1163 is unchanged.

## Verification

`scripts/ci/msil-via-tir/externdelegates.l` (a `Thread(ThreadStart)` constructor and the instance stubs: the three stubs lower;
the caller's lambda-to-named-delegate argument is a counted fallback, tracked for the call-site port), `externstubs_nullable.l`.
lyric-stdlib has no extern stub left on the AST front half. With the lowering off, the output of lyric-stdlib, lyric-web,
lyric-db, lyric-grpc and lyric-mail is byte-identical to the previous compiler's. The stubs still counted are the generic ones
(`ConcurrentDictionary`: `newConcurrentDict[K, V]`, `cdTryGetValue`, ..., and the AST middle end's copies of them: 24 in lyric-ws
and lyric-resilience), the next port.
