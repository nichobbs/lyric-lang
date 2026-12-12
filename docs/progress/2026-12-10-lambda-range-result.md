# An inferred lambda result of range arithmetic is not range-checked (docs/70 phase 3c part 14, D1285)

`{ k: Int range 0 ..= 3 -> k * 2 }` yields 4 for `k = 2` from TIR as on the AST path: the builder no longer converts the underlying-typed body to the range the checker infers for the result. Pinned by `tir_build_self_test.l` and `scripts/ci/jvm-via-tir/lamrange.l`.
