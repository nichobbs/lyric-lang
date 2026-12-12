# D1311 - the AST monomorphiser's diagnostics other than M0001 need no port to the typed IR (docs/70 phase 4c part 19)

**Status:** accepted (extends D1309, D1310)

A package that stops running AST `Lyric.Mono` must not lose a diagnostic it raised. M0001 is ported (D1310). For each of the others the reachable case on the real pipeline was examined (D1309's audit lists the sites):

| Code | What it said | Why the typed IR needs no port |
|---|---|---|
| M0002, M0004 | a generic call the AST pass could not specialise / could not infer an imported generic's arguments | the type checker reports an unpinned type argument as `T0224` before mono runs (`noteUnrecordedImportedCall` says so: it is an internal-invariant check); the typed IR has no unresolved type (`I0001`/`I0002` gate) and `Tir.Mono` raises `I0007` for an instantiation it cannot make. Pinned by the corpus case `unpinned_type_argument` (`T0224`). |
| M0003 | the specialisation budget (10000) | the same condition as `Tir.Mono`'s `M0010` (polymorphic recursion: the instances need ever larger type arguments), which `Tir.Mono` reports at once through a key-length limit instead of after 10000 instances. Pinned by `tir_mono_self_test.l` ("polymorphic recursion ends with a diagnostic"). The code differs (`M0010`): the AST pass's text names a budget that no longer exists on the typed IR. |
| M0005, M0006 | a record `.copy` the AST pass could not desugar (a shared synthesised position; a receiver whose record type is unknown after specialisation) | limits of the AST desugaring. The typed IR has a native record `.copy` typed by the checker; both backends lower it from the typed IR. |
| M0007 | a specialisation that does not type-check again once its arguments are substituted (declaring package unavailable; body failing the re-check) | an artefact of re-checking an AST specialisation. The typed IR re-checks nothing: the generic body is checked once, over its parameters, and `Tir.Mono`'s instance carries the unsigned and struct operations (`Tir.Unsigned`). A carried generic whose body is not available is not instantiated (it stays on the AST path, D1176). The new fixture `scripts/ci/msil-via-tir/generic_unsigned.l` pins the case M0007 existed for (a comparison and a division on a type parameter bound to `UInt`/`ULong` past the sign bit) on the typed IR. |
| M0009 | a woven aspect contract calling a generic that needs a re-check (D304) | gone since D393: aspects are woven before the check, so the contract is checked like user code and there is no second mono pass; the code is no longer emitted. |
| M0008 | an operator-bound specialisation needing the re-check (D304 names it) | the same re-check as M0007, same reasoning. |

If a reachable case of one of these codes on the typed IR path is found later, it is ported then, with a compile-fail case in `testdata/reject/`.
