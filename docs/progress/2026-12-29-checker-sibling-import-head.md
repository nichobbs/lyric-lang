# The checker reports a sibling file's import head as T0219 (#8894)

An import alias, bare-import tail or renamed import that only another file of
the package binds is now T0219 from the type checker, not only from
`Lyric.AliasRewriter`.

A path that already begins with an imported package (`Testing.C.f` beside
`import Std.Testing` in a sibling) is qualified, so it is neither expanded nor
reported.  The alias of an imported record in a consumer's signature (#10441,
fixed by #10438) now has a test on dotnet and the JVM.
