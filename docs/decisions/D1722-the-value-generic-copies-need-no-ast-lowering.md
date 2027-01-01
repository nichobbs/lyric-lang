# D1722: the value-generic copies need no AST lowering (#8613)

**Status:** accepted; implemented. Supersedes D1599's statement that `lowerArrays` remains for the copies that specialise a value-generic record or union.

## Context

`lowerArrays` and `lowerRecordEq` had one caller: after the middle end re-checked each specialisation of a value-generic record for M0007, it rewrote the array operations and `==` in that copy's method bodies and array field defaults on the AST. Every function body, and every field default a construction uses, is built from the typed IR, so nothing read the result. Skipping the rewrite changed no result on dotnet, the JVM or native.

The rewrite was also the only reader of seven of the checker's span-keyed tables.

## Decision

`lowerArrays`, `lowerRecordEq`, `lowerArrayIntrinsicsToLists` and their files (`array_ops.l`, `distinct_ops.l`, `ast_build.l`) are deleted, with the intrinsics only they spelled. The per-specialisation re-check stays and reports M0007. The tables `arrayIndexSites`, `arrayLenSites`, `arraySliceSites`, `arrayForSites`, `arrayLiteralSites`, `bufferPointerSites` and `arrayEqSites` are deleted rather than re-keyed by `NodeId`; the checks beside them report the same diagnostics as before.

The checker no longer decides which array accesses need no bounds check. The native lowering decides that from the typed IR, and dotnet and the JVM check every access. The two checker tests of the deleted flag are removed; their cases (a range wider than the array, a full `ULong` range) are now asserted on the native IR in `llvm_fixed_array_self_test.l`.
