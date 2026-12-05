# JVM TIR lowers list compound assignment and `indexOf` (D1115)

docs/70 phase 4b part 7, #8613. `xs[i] op= v` on a `List` and `List.indexOf`/`lastIndexOf` lower from TIR. Covered by `scripts/ci/jvm-via-tir/listops.l`; `collfallbacks.l` no longer lists them as fallbacks.
