# D1635: the type checker expands import aliases and renames itself (docs/70 §4.4, #8894)

**Status:** accepted; implemented. `Lyric.AliasRewriter` still runs until the backends stop reading names from the AST.

## Context

`Lyric.AliasRewriter` rewrites `import ... as` and renamed imports into full paths before the checker runs. Without it the checker left many such references untyped (no diagnostic, a silent `TyError`) or rejected them.

## Decision

- The checker expands a reference's head where it is used: `Lyric.Resolve.expandImportHead` answers for the file's import heads (aliases and bare-import tails) and renames. A local of the head's name hides the import.
- Expressions, match-arm and record patterns and `where` bounds are expanded; the node keeps its `NodeId`, so the checker's side tables are the written node's.
- Type expressions already resolve through the resolver.

Removing the rewriter waits for the backends to take names from the typed IR and `TTypeDecl` headers (#8894 slices 3-5).
