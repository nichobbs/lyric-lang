# The alias rewriter is deleted (D1689, #8894)

`Lyric.AliasRewriter` is gone: the checker expands import heads and renames, and reports T0219 for a type written through a sibling file's alias. `Lyric.TypeAliasResolve` is gone too: the checker names aliases in diagnostics from its symbol table, on every target.
