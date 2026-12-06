# JVM backend: the typed-IR lowering is the default (D1123)

`lyric build --target jvm` lowers each function the typed IR covers from the typed IR and keeps the others on the AST lowering, counted with their reason (docs/70 phase 4b, D1123). `--no-via-tir` / `LYRIC_JVM_VIA_TIR=0` is the AST baseline; `--via-tir` prints the report. Strict mode (D1124) and the deletion of the AST lowering (D1125) wait for a report of zero, which depends on phase 5 (#9737).

- The AST lambdas of a function replaced by its TIR lowering are no longer left in the jar (`closure-zero-overhead-jvm` passes with the default on, #9735); the shared `$Ref$` and `$Sam$` classes are kept.
- The three `compiler-self-tests-jvm` jobs run the default and publish the fallback report; the on/off comparison of every step (`run-ci-job-steps.py`, `jvm-census-diff.sh`) shows no difference.
