# Type rewrite split out of the alias pass (#8894, D1634)

The AST walk that substituted aliases, lowered arrays to lists, stamped array
lengths and specialised or erased value-generic records is now
`Lyric.TypeRewrite`, configured by a typed record instead of reserved keys in
the alias map. `Lyric.TypeAliasResolve` only builds the alias table. The
checker also accepts a range subtype over an alias of a numeric type
(`type Age = N range 0 ..= 150`), which only built before because the alias
pass rewrote it first.
