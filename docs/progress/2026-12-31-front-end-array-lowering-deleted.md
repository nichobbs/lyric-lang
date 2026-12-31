# The front-end check no longer lowers arrays (docs/70 phase 3c, D1599)

The `array[N, T]` rewrite is gone from `pipeCheckFront` and from the native bundled-stdlib check, so every error-free stdlib check is cached (#8613). `synSpan()` / `noSourceSpan()` removal remains.
