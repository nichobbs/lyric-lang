# JVM on TIR: the erased member of a generic `impl` method (docs/70 phase 4b part 15, D1302)

`unitgeneric`'s `Id.apply` lowers from its one generic TIR member under the AST's erased `(Object)Object` descriptor: 5 of 5 functions from TIR, 4 of 5 before. Strict mode's e2e check now forces its fallback with `LYRIC_JVM_VIA_TIR_SKIP`, as no fixture has one left.
