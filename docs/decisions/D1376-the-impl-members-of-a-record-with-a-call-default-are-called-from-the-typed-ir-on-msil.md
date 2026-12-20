# D1376: the `impl` members of a record with a call default are called from the typed IR on MSIL (docs/70 phase 4c part 20)

**Status:** accepted; implemented. Extends D1313 and D970.

## Context

A `@stubbable` interface gets a synthesised `Stub` record whose counter field has the default `makeStubCounter()`, a call. The TIR builder marks a record `isRecord` only when every field default is a literal (`withRecordInfo`: a record "whose declared default is any other expression is not marked, so its zero is left to the backend"). The MSIL environment collected the classes whose `impl` members can be called from `records`, which is built from the `isRecord` entries, so such a record had no `impl` callee: every call of a stub member, and every `await` of an async one, was "a call of a function the code generator does not know: Pkg::RepoStub::$impl(Repo)::findById(Int)" and the caller stayed on the AST path. The same held for any hand-written record with a call default and an `impl`.

## Decision

The environment also admits as a class with callable `impl` members any non-generic `record` or exposed record of the unit that has fields (the classes the AST lowering registered as plain records, `plainRecordClasses`), whether or not the builder marked it. An opaque or protected type also registers a constructor token and stays out: its members are not called as a record's are (`protected_iface_impl_self_type_nested_self_test` caught the first version, which admitted them). Only the callee lookup changes: the record layout table (`records`), and with it construction and field reads, is as before, so a record the builder leaves unmarked is still not constructed from literals by a pass of the typed IR.

## Verification

`scripts/ci/msil-via-tir/stub_impl_call.l` (7 of 7 functions from TIR): a record with `n: Int = twice(2)` and an `impl` called through it, and an `@stubbable` interface with async members awaited through the stub record; the AST and TIR builds print the same.
