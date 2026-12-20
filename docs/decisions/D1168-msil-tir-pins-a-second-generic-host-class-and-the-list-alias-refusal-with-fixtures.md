# D1168: fixtures pin a second generic host class and the List-alias refusal of generic extern stub instances (docs/70 phase 4c, part 9, slice 6)

**Status:** accepted; implemented. Extends D1166 (which is unchanged).

## Context

D1166 maps a generic host class applied to arguments to `object` in the TIR lowering and emits instances of generic `@externTarget` stubs over it, and refuses an instance whose signature is a `List` or `Dictionary` host type (`externHasTypedCollectionMsil`), because the AST lowering erases an extern alias of such a class to `object` where the TIR types it concretely. Review of #9775 asked for a second generic host class beside `ConcurrentDictionary` and `Monitor`, and for a fixture that pins the refusal, which only `generic_extern_methodspec_self_test` and `make ilverify` covered.

## Decision

No compiler change. `scripts/ci/msil-via-tir/externgeneric.l` gains `ConcurrentQueue` (constructor, instance `Enqueue`, property `Count`), whose instances lower from TIR with output identical to the AST build. `externgeneric_list.l` declares the `ListOf[T]` alias of `System.Collections.Generic.List`1` (the shape of `generic_extern_methodspec_self_test`) and requires the census to name `a parameter or result that is a List or Dictionary host type` as the fallback, with the program printing the same on both paths. Both run in `msil-via-tir-e2e.sh`.

## Verification

`msil-via-tir-e2e.sh` passes (`externgeneric`, `externgeneric_list`).
