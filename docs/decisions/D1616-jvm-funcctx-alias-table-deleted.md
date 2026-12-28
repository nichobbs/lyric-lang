# D1616: the JVM body context carries no alias table (docs/70 phase 4b, #8894)

**Status:** accepted; implemented. Follows D1438.

## Context

`FuncCtx.aliasTargets` was written and never read once function bodies were lowered from the typed IR, and the JVM bridge's single-file alias wrapper had no caller.

## Decision

Delete the field, the parameters that only fed it, the wrapper, and `bareCalleeName`/`anyHolderMode`, which lost their callers in D1613. The header functions still resolve function-type aliases with `BareFuncRef.collectFuncAliasTargets`, which #8894's type-declaration work replaces.
