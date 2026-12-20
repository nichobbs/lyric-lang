# Interface format 10 and the dependency-items census (docs/70 phase 5b, D1171)

Format 10 adds per-declaration attributes (`IfAttrs`: source position, `ref`/`foreign`, derives, `@sendable`, `@io`, in-body methods, `@externTarget` data, extern type names, `extern func` symbols). Readers accept 8, 9 and 10; an older artifact's attributes read as not carried.

`Lyric.IfaceItems` builds a package's declaration items from its interface, and `lyric interface census` compares them with the contract metadata's items per package (see D1171). The checker still reads the contract metadata path; switching a package over waits for its census to be empty.

Slice 3 (D1172): the interface records `impl Iface for Target` of the package's public types (`IfKImpl`/`IfDImpl`); `Lyric.IfaceItems` rebuilds them and `lyric interface census` compares them. Census: compiler bundle 115 of 115 packages, stdlib 103 of 108 (unchanged: `Std.Time`'s two extern aliases of one host type, and four packages with carried private generics).

D1173: the checker switch to interface-built items waits for the MSIL and JVM AST lowering deletions (the default-thunk ABI, D482). `scripts/ci/iface-census.sh` (run by `compiler-self-tests-batch.sh`) keeps the compiler bundle's census at parity in CI.

D1175: the interface carries the typed TIR body of each exported generic function (`IfDecl.body`), with a full expression/statement/pattern codec, `Lyric.Tir.Build.buildPackageBodies` and `readCarriedBody`; `lyric interface census` counts how many exported generics carry one (88 of 95 in the stdlib; the rest are host-bound `@externTarget` functions). Contract metadata and `generic_carry.l` stay until Tir.Mono and the backends consume the bodies. Q-TIR-006 records the open question for wire and config templates.

D1176: hidden exports on the interface side: `IfHidden` visibility, the closure of private callees of carried bodies (a generic one carries its own body), private protected types as hidden declarations. Census: standard library 108 of 108, compiler bundle 115 of 115 (parity with the contract metadata, including its carried `__priv_*` copies). Emission and consumption are 4b/4c and 3c.
