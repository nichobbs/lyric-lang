# 2026-12-15: JVM strict mode (D1124) and the census of what remains

docs/70 phase 4b, part 12, slice 6.

- D1124: `LYRIC_JVM_TIR_STRICT=1` turns a function left on the AST path (apart from `no TIR body`, which waits on phase 5) into `error[J0010]`; `jvm-via-tir-e2e.sh` pins that it refuses `unsignedparam.l` and builds `charops.l`.
- Local census over the compiler self-test corpus, with the buffer, callback, generator, `V<n>` and host `Iterable` slices merged: 2484 of 2598 program functions and 2000 of 2001 bundled functions lower from TIR (114 on the AST path). The ranked groups and what each needs are in D1124; the largest are `no TIR body` (36, phase 5), methods with defaulted or overloaded parameters (24), and distinct and range type operators (15).
- D1252: operators and compound assignments on a distinct type, and calls of methods with `out`/`inout` parameters, lower from TIR (`distinctarith.l`; the ranked groups above shrink by 15 and about 10 functions).
- D1255: the census on main after D1124 and D1252: 3177 of 3285 program functions and 2043 of 2044 bundled functions lower from TIR (41 of the 108 left are the phase-5 `no TIR body`); the ranked remainder is in the decision. The compound operator of an assignment is named for every kind (`compoundOperator`), and `distinctoverflow.l` pins the range panic through `from`.
