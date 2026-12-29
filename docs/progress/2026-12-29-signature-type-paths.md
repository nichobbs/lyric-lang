# Signature types are spelled by the resolver (#8894, D1637)

The types that identify a declaration (parameter types, and an `impl`'s interface and target) are now spelled by their package path in `Lyric.Resolve`, not by the alias rewriter. Package interfaces are unchanged.
