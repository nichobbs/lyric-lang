# 2026-12-07: `Tir.Mono` specialises carried generic bodies (D1211)

docs/70 phase 3c part 11, slice 3 (docs/70 section 9.4).

- `Lyric.Tir.Mono.monoBundleCarried` takes a provider of a generic function's carried body (`readCarriedBody` over the consumer's interner); `instCallee` asks it for a generic callee the bundle does not declare and instantiates the body it returns. Without a provider nothing changes.
- Pinned by `tir_mono_self_test.l`. The pipeline wiring (a provider over the restored dependencies' interfaces) and the deletion of `generic_carry.l` wait for the backends' hidden exports (4b, 4c).
