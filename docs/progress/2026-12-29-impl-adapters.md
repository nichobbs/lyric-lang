# `impl` of a local interface for another package's type on dotnet and the JVM (#10456, D1658)

The case D1657 allows now builds on `--target dotnet` and `--target jvm`: values
used as the interface are wrapped in an adapter, direct calls stay static.  Also
fixed: `case x is T` on an interface value on `--target dotnet` (I0004, even for
a same-package `impl`).  New diagnostics: T0267 (method name clash), I0044
(generic target on dotnet, #10477).  `scripts/ci/foreign-impl-e2e.sh` covers all
three targets.
