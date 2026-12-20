# JVM: an async function bound to a local is awaited through it (D1410, #10034)

`val g = fetchOne; await g()` lowers from TIR on `--target jvm`: an `async func` is a synchronous method there, so its function value is the ordinary closure and an await of a call through it is a pass-through. The new `check_tir_only` fixture `async_func_values` in `jvm-via-tir-e2e.sh` builds it from TIR only and asserts the output; with D1402 (MSIL) and D1409 (native) all three backends cover the shape.
