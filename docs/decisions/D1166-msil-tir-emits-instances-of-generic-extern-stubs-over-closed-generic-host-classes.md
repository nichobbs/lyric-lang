# D1166: an instance of a generic `@externTarget` stub over a closed generic host class is emitted from TIR (docs/70 phase 4c, part 9, slice 4)

**Status:** accepted; implemented. Extends D1163, D1164 and D975.

## Context

`ConcurrentDictionary` and `Monitor` reach Lyric through generic stubs (`newConcurrentDict[K, V]`, `cdTryGetValue[K, V](dict: in
ConcurrentDict[K, V], key: in K, value: out V)`, `monitorEnter[T](obj: in T)`). `Tir.Mono` makes an instance of each at its
type arguments (D975), and the instance has no body: the TIR lowering refused it, with `a parameter of type extern
ConcurrentDictionary`2[String, ...]` (a generic host class had no MSIL type) or `no body`, and so refused every caller
(`a call of a function the code generator does not know`). They were the largest remaining group of the libraries
after D1164: 24 stubs and about 26 call sites in lyric-ws and lyric-resilience.

## Decision

A generic host class applied to its arguments (`ConcurrentDictionary`2` over `[String, X]`) is `object` in the TIR lowering's
signatures and slots, its type arguments erased, as the AST lowering holds a value of it; a generic host struct keeps no MSIL
type. An instance whose function carries `externTarget` is a candidate of `tirInstancesMsil` built from its stub (D1163): its
signature is what the AST lowering declares for a wrapper (the stub's header types, the pointee of an `out` or `inout`
parameter in the callee signature as the AST lowering registers it, the result `stub.retTy`), its method header makes the
pointees managed pointers, and its body is `emitExternStubBody`: the shared resolve-then-emit of the stub over its host member
(a target that resolves to no member throws on call, as on the AST path), run through a `FuncCtx` of the instance. An instance
whose stub the TIR types do not describe stays a counted fallback with its reason.

## Verification

`scripts/ci/msil-via-tir/externgeneric.l` (`ConcurrentDictionary`: constructor, `TryAdd`, `TryGetValue` with an `out`
parameter; `ConcurrentQueue`: constructor, `Enqueue`, `Count`; `Monitor.Enter`/`Exit` at a record) and `externgeneric_list.l` (the `List`-alias refusal below, with its reason): identical output to the AST build; the only fallbacks are the generic
originals and copies of the AST middle end. lyric-ws lowers 169 of 187 functions (131 before) and lyric-resilience 26 of
34; their test suites pass with the lowering on and off.

## Limits found on the way

A generic extern stub whose value type argument is a scalar returns `null` through the erased `out` parameter for a missing key,
and the wrapper unboxes it (`NullReferenceException`): the AST path does the same, and the TIR path reproduces it; a `String`
value (as lyric-ws uses) has a well-defined miss. Fixing the unbox of a missing `out` value is a separate change to the shared
stub emission.

An instance whose parameter or result is a `List` or `Dictionary` host type stays on the AST copy. The AST lowering holds an extern
alias of such a class (`extern type ListOf[T] = "System.Collections.Generic.List`1"`) as `object`, its type arguments erased, and the
TIR sees the host collection and types it as a concrete `List<string>`; an instance has no AST stub to agree with, so emitting it
made a `List<object>` where the header promised a `List<string>` (`generic_extern_methodspec_self_test`, found by `make ilverify`
with the default flipped, D1167). The instance is refused with its reason, and its callers keep calling the AST copy.

