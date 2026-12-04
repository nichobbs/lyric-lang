# JVM TIR lowers `for` over host collections (D1101)

docs/70 phase 4b part 7, #8613. `for` over a `Set` and the key and value views of a `Map` lowers from TIR through the host `Iterator`. Covered by `scripts/ci/jvm-via-tir/setloops.l`.
