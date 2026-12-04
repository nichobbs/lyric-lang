# D1037 - Covariant conversions are typed helper functions in the TIR

**Status:** shipped

A value that flows into a generic type over a supertype of its type argument (`Result[English, E]` into `Result[Greeter, E]`, a `List[English]` into `List[Greeter]`, a recursive `Tree`) is passed through a conversion function the type checker synthesises (`__lyric_cov_N`, `SymbolTable.covariantSites`, D211). The builder converts a union or record itself (D486) but left a host collection and a recursive union as a `CvCovariant` node, which native refuses ("a conversion (covariant)": `greeters` and `tree` of `covariant_conversion_self_test.l`).

`Pipeline.pipeTirSource` (D1034) also passes the covariant sites through their helpers, as the AST path does (`applyCovariantSites`), adds the helpers and checks the file again, for a target that builds the declared instantiation (`bindListLiteralTypes`: dotnet and native, not the JVM, which erases the arguments and keeps its no-op node). Pinned by `scripts/ci/native-via-tir/covariant.l` in `native-via-tir-e2e.sh` (every function from TIR, the AST path's output) and `covariant_conversion_self_test.l` (46 of 46 functions lowered from TIR).
