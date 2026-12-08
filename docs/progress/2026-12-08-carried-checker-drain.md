# Carried checkers are emitted until none is left (D1236)

docs/70 phase 3c, part 12. A construction checker that a carried generic asks for while a later `Tir.Mono` drain runs (a generic reached from another generic's instance) was recorded and never emitted. `monoBundleCarried` now loops (`emitCarriedFns` with a cursor, drain, interface-method instantiation) until neither list grows. `tir_mono_self_test.l` covers a two-level carried call whose inner generic returns an invariant type.
