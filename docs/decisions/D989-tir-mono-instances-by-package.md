# D989: `instancesByPackage`, where a JVM backend places a `Tir.Mono` instance (docs/70 phase 4b, slice 26)

Status: accepted; the placement function ships. The bridge integration of D1001 (dependency TIR for the whole bundle, one `Tir.Mono` run, the call registry built from the whole result) is the next slice.

## Decision

D1001 settles that a backend that makes a package a unit places each instance in the package that declares its generic, and that the placement is a pure function of `MonoResult` with no field added to `InstanceInfo`. `Lyric.Tir.Mono.instancesByPackage(r)` is that function: it returns, by package name, the instance function declarations and symbol entries (`PlacedInstances`) of the instances package. The home of an instance is the package of `r.pkgs` whose DefPath names, symbol entries or function declarations hold `InstanceInfo.origin` (the generic's own entry is gone from the output, so the `names` map the builder wrote for the input package is what answers). A function of the instances package that is not in the instance table (an impl-method instance, an equality function the pass adds) and an instance whose generic no package declares stay under `instancesPackageName()`, so nothing is lost and a backend can place them in the caller's package or keep them together. `MonoResult` and native are unchanged.

## Verification

`tir_mono_self_test.l` builds two packages over one `DefPathInterner` (`Lib` with `pub func ident[T]`, `App` calling it at `Int`) and checks the one instance is placed in `Lib` and none in `App`; and a one-package bundle checks every instance function is placed exactly once.
