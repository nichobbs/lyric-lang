# The typed IR declares a package's types (#8894)

`TPackage` has `types`, `externFuncs` and `configs` (`lyric-compiler/lyric/tir/tir_decl.l`): what a backend builds class, field, token and layout headers from, with every written type resolved and fields, cases and members in source order. `Lyric.Tir.Build` (`build_types.l`) makes them for a package of the build, `Lyric.Iface.typeDeclsOfIface` (`iface_types.l`) for a restored one, and `Lyric.Tir.Verify` (`verify_types.l`) checks that they are closed and agree with the package's symbols in name, type and order. A declaration that does not convert is left out and counted in the I0002 census.

No backend reads them yet: that is slices 3 to 5 of #8894. Tests: `tir_build_self_test.l`, `tir_verify_self_test.l`, `iface_build_self_test.l` (the declarations read from an interface equal the ones built from source).
