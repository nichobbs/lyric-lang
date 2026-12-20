# D1449 - MSIL types an extern alias of a host `List` or `Dictionary` as the closed host type on both paths (docs/70 phase 4c part 26)

**Status:** accepted; implemented (the strict census families `typed_ffi_delegate`, `generic_extern_methodspec` and the host-collection instances of `generic_extern_valuetype_instance`; #9738 follow-up on the representation question).

## Context

`extern type ListOf[T] = "System.Collections.Generic.List`1"` names the same host class as Lyric's own `List[T]`. The typed IR types a value of either as `List<E>` (`MConcreteList`); the AST lowering erased the alias to `object`. An instance of a generic `@externTarget` function over such a type had no AST stub to agree with, so `externHasTypedCollectionMsil` refused it and its callers stayed on the AST copy. Strict mode (D1403) turned the refusal into an error: about 26 census refusals.

## Decision

One representation: the closed host type. `List<int>` and `Dictionary<K, V>` in every signature, local and value, on both paths.

- The refusal `externHasTypedCollectionMsil` is removed from the instance path; the instance header is the one `externInstanceHeaderMsil` builds from the typed stub.
- `emitGenericExternMember` and `externGenericReifiedMsil`: a constructor whose result type is a concrete list or map builds `List`1<E>` / `Dictionary`2<K,V>` from those arguments (the receiver case existed, #7422), not the `<object,...>` erasure. Before, a `newListOf[Int]()` built a `List<object>` that the typed callers cast to `List<int>` and failed with `InvalidCastException`.
- `externDelegateSlotOfInfoMsil`: when the receiver (or constructed result) is a concrete list or map, the `!N` positions of a named delegate parameter (`Predicate<T>`, `Comparison<T>`) are closed with its arguments (`closeDeclaringArgsMsil`). Before, a reified receiver skipped the named-delegate bridge and the lambda arrived as a `Func`.

## Restored packages

A restored package's contract metadata records declarations, not emitted signatures. A generic `@externTarget` function is recorded generic, and each consumer builds its own instances, so a consumer never calls a library-built instance with a `List<int>` where the library holds `object`. A non-generic extern wrapper keeps the AST stub's signature, which this change does not touch. No metadata format change is needed.

## Verification

Under `LYRIC_MSIL_TIR_STRICT=1`: `typed_ffi_delegate_self_test` 13 of 13, `generic_extern_methodspec_self_test` 10 of 10. Without strict mode: `auto_ffi_self_test` 33 of 33, `lyric-grpc` dotnet suites.
