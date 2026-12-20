# MSIL on TIR: members with type parameters of their own get `Tir.Mono` instances (docs/70 phase 4c part 17, D1320)

`Tir.Mono` has a functions-only mode for MSIL that instantiates a call of a member with type parameters of its own (`Box[Int].mapTo[String]`) at closed arguments into a static function in `__TirInstances`; the JVM keeps the erased member. The erased member stays as the expected fallback ("a generic function", strict-tolerated). Pinned by `tir_mono_self_test.l` and `scripts/ci/msil-via-tir/own_params.l`.
