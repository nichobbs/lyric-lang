# Native: instances over NativeWeak register from TIR (D1075)

Docs/70 phase 4a, #9370 item 1. `Option[NativeWeak[T]]` and similar instances register with the weak marker type, so `mapGet` on a map of weak references lowers from TIR.
