# MSIL on TIR: the `ValueTask<T>` result of an extern stub (docs/70 phase 4c part 17, D1343)

An extern stub whose result is a `ValueTask<T>` alias, and a function-typed parameter whose result is one, take the closed value type from TIR; the two `Std.HttpHost` stub fallbacks of that shape are gone. Pinned by `scripts/ci/msil-via-tir/valuetask_stub.l`.
