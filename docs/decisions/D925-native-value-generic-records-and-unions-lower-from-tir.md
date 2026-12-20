# D925: value-generic records and unions lower from TIR on native

Status: accepted (docs/70 phase 4a, #8613; follows D924).

## Decision

D924 mapped an instance of a value-generic protected type to its specialisation (`Ring[3]` is `Ring__V3`, D169). The same rule now covers the rest of the value-generic family:

1. **Unions.** `registerTirInstances` registers an instance of a value-generic union with no type arguments left (`Shape[3]`) from `unionDefs` under the specialisation's key, with its case symbols, as it does an instance of a generic union (`genericUnionDefs`).
2. **Record methods and functions over them.** The AST specialiser names a method of a value-generic record `Ints.sum__V3` (D173) and a specialisation of a generic function over one `firstOf__String__V2`. `tirAstTypeKey` spells a length argument `V<n>`, so `registerTirInstanceFns` finds the AST copy of a TIR instance `Ints.sum[3]` or `firstOf[String,2]` by the name it already derives for a type argument, and `tirTry` lowers that copy from the instance's TIR.
3. Records with a length argument and no type arguments left are registered from `recordDefs` (D924); nothing else changes in how a record, a union or a method is lowered.

## Consequences

`value_generic_record_self_test.l` lowers 47 of 47 functions from TIR with `LYRIC_NATIVE_VIA_TIR=1` (it was 14 of 47) and passes on native. `Tir.Mono` is unchanged by this entry (D924's member instantiation already covers a record's methods).
