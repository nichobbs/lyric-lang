# D1197 - JVM TIR copies a record with an array field from its declared field type

**Status:** shipped

An `array[N, T]` of a reference element and a `List[T]` are both a `java.util.ArrayList` in a record's JVM layout, so `Jvm.TirLower.lowerCopy` could not tell whether a field it did not update was to be copied (an array has value semantics) or shared (a `List` is a reference), and kept every copy of a record with such a field on the AST path (the census group "a copy of a record with an array field": `Ui.PluginWidgets`, `Ui.Native.*`, `OTel.Types`). `lowerCopy` now reads the field's declared type from the record's entry (`declaredFieldTy`): a `TArray` field gets the shallow copy `XArrayCopy` has (`emitArrayCopyOnStack`; an array of arrays keeps its own fallback), a field of any other type is loaded as it is, and a layout field the entry does not describe keeps the fallback. A typed primitive array is still copied by `Arrays.copyOf`.

Pinned by `scripts/ci/jvm-via-tir/recordcopyarray.l` in `jvm-via-tir-e2e.sh` (3 of 3 functions lowered from TIR, output identical to the AST path: the original's array mutated after the copy is not seen by the copy, the `List` is).
