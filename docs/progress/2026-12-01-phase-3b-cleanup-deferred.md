# Phase 3b: the span cleanup waits for the AST backends to leave (D960, #8613)

docs/70's 3b status line now records what shipped (D390 to D393) and why the last step, cause spans in place of allocator spans and no `synSpan()`/`noSourceSpan()`, waits for phases 4b and 4c: 53 span-keyed checker tables are still read by the dotnet and JVM AST backends.
