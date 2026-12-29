# Front-end AST body rewrites deleted (docs/70 phase 3c, D1597)

The invariant-construction, distinct-operator, record, overflow and range rewrites no longer run in `pipeCheckFront`; their passes and the checker tables that only they read are deleted (#8613). The mode checker sees source-level bodies for these constructs.

Still on the AST: covariant, show and array lowering, and `synSpan()` / `noSourceSpan()` removal.
