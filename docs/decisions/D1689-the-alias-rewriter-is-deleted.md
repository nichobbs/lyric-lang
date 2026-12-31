# D1689: `Lyric.AliasRewriter` and `Lyric.TypeAliasResolve` are deleted (docs/70 §4.4, §13, #8894)

**Status:** accepted; implemented.

## Context

The checker expands import aliases, renames and import heads itself (`canonicalRef`, D313), `Lyric.Resolve.canonicalSignatureTypes` spells signature types by package path (D1637), and names in spliced template nodes resolve in the template's file (D1636). The bridges and the pipeline still ran `Lyric.AliasRewriter` over the AST.

## Decision

- `Lyric.AliasRewriter` and its self-test are deleted. Later passes read the paths the checker expanded (`Lyric.Pipeline.applyCheckedRefs` over `SymbolTable.canonicalByNode`).
- A type written through an import alias or rename that only a sibling file binds is T0219 from the checker (`resolveTypePath`), as expressions already were.
- The rewriter's behaviour is pinned by `import_head_self_test.l`, now in the compiler self-test batch, and the per-file import tests of `typechecker_self_test.l`.
- `Lyric.TypeAliasResolve` is deleted. Diagnostics that name an alias ("`Meters` (aka Long)") look the written name up in the symbol table (`renderTypeExpr`), so they read the same on every target; `TypeExpr.aliasName` is removed.
- The JVM bridge builds headers from the files as expanded; typed declarations already carry the alias targets.
- The alias substitution of `Lyric.TypeRewrite` stays: the native bridge uses it.
