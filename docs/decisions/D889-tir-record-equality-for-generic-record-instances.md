# D889 - `==` through a type parameter at an instance of a generic record calls an instantiated structural equality

**Status:** accepted, implemented in `Lyric.Tir.Build` (`build_eqfn.l`, `recordEqStep`) and `Lyric.Tir.Mono` (docs/70 phase 3c, §7.2; extends D888, closes #9500's generic-record half)

## Decision

1. **A generic record gets a generic equality template.** `buildRecordEqFn` builds `Pkg::__lyric_eq_Box(Box,Box)` over the record's own parameters (`Box[T]`: `a: Box[T], b: Box[T]`), from the checker's `RecordEqSite` of `Box[T]` (the parameters erased to opaque leaves, which `collectEqLeaves` already does), in `PackageBuild.eqFns`. `recordEqStep` reads a field of a generic record through `recordFieldsAt`: the declared field types converted with the record's parameters bound to the record's symbol, then replaced by the arguments of the value's type. A comparison written directly at `Box[Int]` expands structurally too, where it kept `IoEq` before.
2. **Mono instantiates the template for an instance whose arguments compare plainly.** When the substituted operand type is an instance of a generic record, `Lyric.Tir.Mono` writes `__lyric_eq_Box__Int` (`mFnDecl` over the template with the instance's arguments) and calls it. Its leaves are `IoEq` at the arguments, which the same rewrite turns into calls for a record argument. The function is a closed top-level function, not a generic instance, so the native backend registers it as a TIR-only function like D888's.
3. **Only arguments whose `==` is the plain one qualify (`eqPlainAt`).** A scalar other than `Float`/`Double`, a record with an equality function, or an instance of a generic record whose arguments qualify. `Float`/`Double` (the `NaN` rule, D172), arrays, tuples, unions and distinct types holding them are compared by shape in the record's own site, which the template cannot state with the argument unknown; those instances keep `IoEq`, as a bare `Float` through a type parameter keeps IEEE `==` (D888).

## Effect

`same[T]` at `Box[Int]`, `Box[Box[Int]]` and `Box[String]` compares by value on the native TIR path; `Box[Double]` and `List[...]` through a type parameter stay on the earlier behaviour (#9500 keeps the `List`/slice half and the shape-compared arguments). `tir_mono_self_test.l` covers the template and the instances, `scripts/ci/native-via-tir/recordeqgeneric.l` the native run under AddressSanitizer.
