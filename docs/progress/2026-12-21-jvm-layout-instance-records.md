# 2026-12-21: the JVM emits a class for each record type `Tir.Mono` makes at a layout-divergent argument

D1540 (docs/70 phase 4c, #10207, PR 4): `Box[UInt]` is its own JVM class with its own copies of the `impl` members, so a direct call, an interface call and an interpolation print the same value on dotnet, the JVM and native. `layoutimpl.l` and `layoutrecords.l` in `jvm-via-tir-e2e.sh`. Unions (PR 3b) and the T0243 consumer check (PR 5) remain.
