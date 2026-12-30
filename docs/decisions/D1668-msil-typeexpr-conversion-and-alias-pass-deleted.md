# D1668: the dotnet backend no longer converts `TypeExpr`s or rewrites aliases on the AST (#8894)

**Status:** accepted; implemented. Follows D1641, D1642, D1643 and D1667.

## Context

After the header, extern-stub and `impl` argument types came from the typed IR, nothing live called the `typeExprToMsil*` family, `cctx.aliasTargets` or `registerTypeAliasMsil`; the bridge still rewrote each file with `Lyric.TypeAliasResolve` before the checker.

## Decision

- The family (`typeExprToMsil*`, `sliceElemMsil*`, `memberTypeExprToMsil`), the alias registry, its registration and the helpers only they used are deleted.
- The dotnet bridge no longer runs the alias rewrite. The checker resolves aliases in their declaring package (#10406), so the typed IR has no alias names, as on native (D1596). The JVM bridge still runs it.
