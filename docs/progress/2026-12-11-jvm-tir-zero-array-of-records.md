# JVM on TIR: the zero value of an array of records or distinct types (docs/70 phase 4b part 17, D1338)

Under the JVM policy `Tir.Mono` writes `XZeroValue(array[N, Record|distinct])` (`N` up to 256) as a list of `N` ordinary zero expressions (`zeroExpr`), so the JVM lowering needs no element zero of its own. Fixture `zerorecs.l`; the `a zero value of array[` prefix stays for larger arrays and other element types.
