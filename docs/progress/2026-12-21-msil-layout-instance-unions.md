# 2026-12-21: MSIL emits a class hierarchy for each union type `Tir.Mono` makes at a layout-divergent argument

D1546 (docs/70 phase 4c, #10207, PR 3b): `Wrap[UInt]` is an abstract base with a class per case on dotnet, so a direct call, an interface call, a nullary case and structural `==` agree with native. `layoutunion.l` in `msil-via-tir-e2e.sh` and `native-via-tir-e2e.sh`. The JVM union half (D1547) and the T0243 consumer check remain.
