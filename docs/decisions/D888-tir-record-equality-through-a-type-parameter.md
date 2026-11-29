# D888 - `==` and `!=` through a type parameter at a record call the record's structural `__eq`

**Status:** accepted, implemented in `Lyric.Tir.Build` (`build_eqfn.l`) and `Lyric.Tir.Mono` (docs/70 phase 3c, §7.2; the item 4a part 10 needs to delete the native AST path)

## Decision

1. **The builder writes a structural equality function per non-generic record.** `buildRecordEqFn` builds `__lyric_eq_R(a: R, b: R): Bool` (a top-level function of the record's package, named like the construction checkers `__lyric_checked_T`, D505, so the native code generator finds it as a TIR-only function) for every record (and exposed record) the package declares when `isStructuralEqRecord` holds (a record that derives `Equals`, or has no `var` field and is not a `ref record`, D157, D164). Its body is the builder's `recordEqCore` over the `RecordEqSite` the checker's `buildRecordEqSite` produces, so arrays (D167), tuples and unions holding arrays, `Float`/`Double` with `NaN` (D172), nested records and distinct types compare exactly as `a == b` written at the record does; no second equality exists. The functions are kept in `PackageBuild.eqFns` (by the record's symbol id), not in `pkg.funcs`: a package whose generics never compare a record carries none of them.
2. **`Lyric.Tir.Mono` calls it where it substitutes a type parameter.** `a == b` in a generic body is one `IoEq` on `T`. When the substituted operand type is a record with an `__eq`, the node becomes `Direct(__eq)` (`IoNot` of it for `!=`), and the function is added to the instances package once, renumbered as an instance body, with its signature entry. A record the builder wrote no function for keeps the `IoEq`: a record with `var` fields or `ref record` means identity there, which is what `IoEq` at a heap record means to the backends, so no separate identity operation is needed.
3. **The builder also derives the site itself when the checker recorded none.** The native and other AST-mono paths build a body `Lyric.Mono` copied from a generic one: its `==` is at a record, but the checker saw a type parameter and recorded no `RecordEqSite`. `structuralEqSiteAt` reads the operand's record type, and when `isStructuralEqRecord` holds builds the site with the checker's own `buildRecordEqSite`, then expands it as an `==` written at the record is. One set of rules serves the AST pass, this path and the `__eq` function.
4. **Scope.** An instantiated generic record (`Box[Int]`) and `==` at a `List`/slice through a type parameter are not rewritten; the first keeps the builder's existing fallback (the leaf path through a generic record cannot be read), the second is by contents in the backends already. Both are tracked in #9500. Native TIR does not lower `==` on a reference-typed identity record yet (#9501).

## Effect

`structural_equality_self_test` "== through a type parameter compares like the bound type" no longer depends on a backend deciding record equality from the type: the TIR after mono carries the structural comparison. `tir_mono_self_test.l` covers `==` and `!=` at a value record, identity at a `ref record`, and one declaration across instances; `scripts/ci/native-via-tir/recordeqgeneric.l` runs heap records through a type parameter on the native TIR path, under AddressSanitizer.

## Native

`llvm_codegen.l` registers a `__lyric_eq_` function of either the unit's own TIR or the instances unit as a TIR-only function, the way it registers `__lyric_checked_` ones, so a native build lowers the call from TIR.
