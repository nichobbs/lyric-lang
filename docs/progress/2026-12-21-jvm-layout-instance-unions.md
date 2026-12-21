# 2026-12-21: the JVM emits a sealed interface for each union type `Tir.Mono` makes at a layout-divergent argument

D1547 (docs/70 phase 4c, #10207, PR 3c): `Wrap[UInt]` is its own sealed interface with its own case classes and copies of the `impl` members, so a direct call, an interface call and structural `==` agree on dotnet, the JVM and native. `layoutunion.l` in `jvm-via-tir-e2e.sh`. The consumer check T0243 (PR 5) remains.
