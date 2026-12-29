# The checker reports a sibling file's import head as T0219 (#8894)

An import alias, bare-import tail or renamed import that only another file of
the package binds is now T0219 from the type checker, not only from
`Lyric.AliasRewriter`.
