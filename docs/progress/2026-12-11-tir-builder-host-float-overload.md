# TIR builder: host overloads chosen from a `Float` argument (docs/70 phase 5b part 4, D1374, #9970)

`Math.abs(x)`, `Math.round(2.6f32)` and `Math.max(x, y)` over `Float`s (and `Math.Abs`, `Math.Max` on .NET) bind the 32-bit host overload instead of the `double` one: the builder's overload scorer ranks a `Float` for the host's `float` / `Single` parameter as an exact fit (`isJvmFloatParamFor`, `isFloatForHostSingle`, `tir/build/build_expr.l`). Pinned by `hostfloat.l` (JVM) and `host_float.l` (.NET).
