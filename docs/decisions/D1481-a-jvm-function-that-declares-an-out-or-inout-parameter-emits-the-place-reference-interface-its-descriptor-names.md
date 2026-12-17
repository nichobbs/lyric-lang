# D1481 — A JVM function that declares an `out` or `inout` parameter emits the place-reference interface its descriptor names (#10138)

**Status:** shipped

A function with an `inout` parameter that nothing in its package called built a jar the JVM refused to start: `NoClassDefFoundError: Lyric/Lyric$Ref$I`. Any kind of `inout` parameter did it, a range type was not needed.

**Cause.** The shared `Lyric/Lyric$Ref$<K>` place-reference interfaces are emitted per package from the helpers the lowering marked as used. The typed-IR lowering marked one where a call site built a place reference (`placeRefClass`), but not where a function declared an `out` or `inout` parameter, although that function's own method descriptor names the interface. A package with the declaration and no call of such a function (a library function its own program never calls) had a descriptor naming a class no one emitted.

**Decision.** The lowering marks the interface of each `out` or `inout` parameter as it declares the parameter (`refParams`), so the package emits every interface its own descriptors name, whether or not a call site in the package passes a place.

**Tests.** `jvm-via-tir/uncalledinout.l` (uncalled `inout` parameters of `Int`, `Long`, `Double`, `String` and `Bool`; the jar must start and print) in `jvm-via-tir-e2e.sh`. `range-refinement-e2e.sh` keeps `bumpIn` in its own case (D1480) and no longer needs to.
