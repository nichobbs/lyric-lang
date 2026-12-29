# Signature types are spelled by the resolver (#8894, D1637)

The types that identify a declaration (parameter types, and an `impl`'s interface and target) are now spelled by their package path in `Lyric.Resolve`, not by the alias rewriter. Package interfaces are unchanged.

A consumer built against a library with aliased, renamed and lambda signature types is covered by `cross_package_generics_self_test.l`. An alias that only a sibling file imports, used in a signature type, is still T0219.
