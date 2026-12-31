# The front-end check no longer rewrites render and covariant call sites (docs/70 phase 3c, D1598)

`pipeCheckFront` appends the synthesized render and covariant functions without rewriting the sites that call them; the typed IR makes those calls (#8613). Array lowering and `synSpan()` / `noSourceSpan()` removal remain.
