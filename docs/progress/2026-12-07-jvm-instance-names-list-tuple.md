# 2026-12-07: JVM instances at `List`, `Map` and tuple arguments lower from TIR (D1214, #9696)

docs/70 phase 3c part 11, slice 6. `astTypeKey` and `tirTopLevelFn` read the TIR's spelling of those type arguments, so the structural `toString` instances of #9696 lower from TIR on the JVM (10 of 10 in `jvm-via-tir/structtostring_generic.l`). A value-generic instance name (`first[3,Int]`) was also tried and not shipped: it exposed a record-layout mismatch between a TIR caller and the AST callee (`ClassCastException`), which belongs to the lowering of value-generic records.
