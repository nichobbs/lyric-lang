# Tir.Mono: a generic method of a type or an `impl` stays one generic member under functions-only (docs/70 phase 3c part 14, D1283)

A generic method of a non-generic record or `impl` is no longer instantiated per call site in functions-only mode, so the JVM's one erased interface method has one TIR member to lower from (the lowering itself is 4b's). `tir_mono_self_test.l` pins it; `jvm-via-tir-e2e.sh`'s `unitgeneric` fallback reason moves to "an overloaded method".
