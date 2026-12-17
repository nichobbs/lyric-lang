# MSIL on TIR: a call of an overloaded method of a restored generic record resolves from the call's argument count (docs/70 phase 4c part 32, D1487)

A call of `combine()` or `combine(2)` on a restored `Pack[T]` that overloads `combine(self)` and `combine(self, v)` no longer draws the strict refusal "a call of a generic function": the lowering takes the registered parameter count from the call's own argument count (`TirLowerEnv.externGenericAt`). Pinned by `scripts/ci/msil-via-tir-restored-overload-e2e.sh`.
