# D1274 - the MSIL TIR lowering builds and reads the standard library's generic records through their TypeRef

**Status:** accepted; implemented (docs/70 phase 4c part 14). Extends D1206 (in-bundle generic records).

## Decision

`genericRecordLayoutMsil` answers a generic record of another assembly (`Std.Collections.MapEntry[K, V]`), which the code generator registers with `caseTypeParamCount` and the producer's open constructor parameters but without `genericTypeArity`, as a `TirGenericRecord` with `byName = false`: its closed instance is `MGenericInst(typeRef, className, args)` (the form the AST lowering gives it), construction is `MNewobjGenericCase` over the record's TypeRef row and a field read is `MCastclassGeneric` plus `MLdfldGeneric` on the same head, which find the TypeRef when no TypeDef exists. `Std.Collections.mapEntries[String,String]` and the code that calls it lower from TIR.

## Verification

New fixture `std_generic_record.l` (`msil-via-tir-e2e.sh`); lyric-search's `esFieldsToJsonObject` has no fallback.
