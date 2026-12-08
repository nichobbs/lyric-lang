# 2026-12-15: JVM via-TIR lowers async generator producers and `for` over a host `Iterable` (D1224, D1245)

docs/70 phase 4b, part 12, slice 1.

- D1224: the producer of an `async func` that yields lowers from TIR (`Jvm.TirLower.lowerTirGeneratorBody`, seam `tirTryGenerator`): the generator class, its fields and its factory stay the AST lowering's, the instructions of `run()` come from the TIR (parameters read from the generator's fields, `XYield` coerced to the element type then `LYield`). A `finally` in a producer is a catch-all handler, because the interrupt that unwinds a closed generator does not enter a typed handler. Producers now count in the census (`generators.l` 4 of 4 to 6 of 6); new fixture `scripts/ci/jvm-via-tir/genproducers.l` (6 of 6).
- D1245: a `for` over a host `java.lang.Iterable` (an `extern type Iterable`, docs/51) lowers from TIR and closes its iterator on every exit (D143). `for_loop_dispose_extern_jvm_self_test.l`: 4 of 12 to 12 of 12 functions lowered from TIR, 0 failures with the lowering on.

With `LYRIC_JVM_VIA_TIR=1` the eight generator self-tests (`async_for_loop_suspend`, `async_generator`, `generator_callee_resolution`, `generator_closure_var_capture`, `generator_control_flow`, `generator_dispose`, `generator_element_type`, `generator_for_loop`) and `tuple_pattern_binding` pass on the JVM, as does `jvm-via-tir-e2e.sh`.
