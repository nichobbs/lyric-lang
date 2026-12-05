# D1114: the JVM TIR lowering gives a `Never` result the descriptor of a `Unit` one

Status: accepted (docs/70 phase 4b).

The code generator's descriptors write a `Never` result as `V`, as they do `Unit`. The TIR lowering had no JVM type for it, so every function declared `: Never`, and every local of that type, stayed on the AST path. `jvmTyOf` now answers `void` for `Never`. The body already ends in an unreachable marker where a call never returns, and a caller's use of such a call needs no value, so nothing else changes.
