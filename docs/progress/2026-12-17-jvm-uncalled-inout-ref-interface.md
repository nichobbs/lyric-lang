# A JVM function with an uncalled `inout` parameter no longer builds a jar that cannot start (D1481, #10138)

The place-reference interface `Lyric/Lyric$Ref$<K>` a function's descriptor names is now emitted when the function declares the `out` or `inout` parameter, not only when a call site passes a place, so the jar of a package that declares such a function and never calls it starts. Fixture: `jvm-via-tir/uncalledinout.l`.
