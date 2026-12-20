# 2026-12-15: JVM via-TIR specialises restored generics from their interfaces' carried bodies (D1248)

docs/70 phase 4b, part 12, slice 4.

- D1248: `jvmBundleTirUnits` passes `pipeCarriedProvider(depDefaults, interner, true, heldBack)` to `TirMono.monoBundleCarried` (new `pipeMonoTirFunctionsOnlyCarried`) when a restored package's interface is registered; `hiddenEmitted` is true because the JVM emits every private function as `public static` (D1222). `MiddleEndOptions.carriedHiddenEmitted` carries that to the `--verify-ir` census: the two-package fixture in `scripts/ci/tir-builder-shapes-e2e.sh` prints `2 generic(s) specialised from a carried body, 0 held back` on the JVM (dotnet: 1 and 1 held back).
- `generic_carry.l` remains: MSIL has not adopted the provider.
