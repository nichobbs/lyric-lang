# D982: `out` and `inout` parameters are lowered from TIR on the JVM, callee side (docs/70 phase 4b, slice 19)

Status: accepted; shipped for the callee side. Slice 19 of the plan of D930.

## Decision

An `out` or `inout` parameter is the caller's place itself (D183): the JVM has no interior pointers, so the parameter is an object implementing `Lyric/Lyric$Ref$<K>` (`K` the descriptor letter of the place's JVM type, `L` for every reference), whose `get()` reads the place and `set(v)` writes it. The TIR lowering takes the parameter's descriptor type from the code generator's own rule (`Lyric$Ref$<K>`), keeps the reference in the parameter's slot, and reads the parameter through `get()` at each use (narrowed to the place's class with a `checkcast`) and writes it through `set(v)` at each assignment, as the AST lowering does. Callee and caller agree only on the descriptor, so a function with by-reference parameters is lowered from TIR while its callers, which build the place references (a local hoisted to a cell, a field reference), stay on the AST path: a call with an `out`/`inout` argument still falls back with "an out or inout argument". The interface classes need nothing new: the AST lowering of the same function has already recorded them for emission.

A compound assignment to such a parameter, a `Byte` place (masked on every read), an `out`/`inout` receiver and a by-reference argument still fall back.

## Verification

`scripts/ci/jvm-via-tir/outparams.l` (an `inout` `Int`, two `out` `Int`s, two `inout` `String`s) is built both ways by `jvm-via-tir-e2e.sh`: the three callees are lowered from TIR, the caller falls back with the counted reason, and the output is the AST path's.
