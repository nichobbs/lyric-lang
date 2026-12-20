# JVM via-TIR: a unit lowers its own generic over another package's instance of the same name (docs/70 phase 3c, D1153)

`Jvm.TirLower.tirTryFunction` and `buildTirLowerEnv` prefer a function of the unit's own package to another package's instance of the same AST name, so two packages that declare a generic of one name each lower their own instance and its calls from TIR. Closes the Tls* "an overloaded function" group of the JVM census (22 bundled functions of `lyric-ws` and `lyric-web`); the `jvm-via-tir-project` fixture gained a private `twice[T]` in both packages.
