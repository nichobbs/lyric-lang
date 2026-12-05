# D1117: the JVM TIR lowering ends an `if`, `match` or block of type `Never` as unreachable

Status: accepted (docs/70 phase 4b); corrects D1114.

D1114 gave a `Never` result the `void` descriptor, which let functions lower whose body is a `match` that returns in every arm, one of them through a `try` whose `catch` returns too (a typical `async func` that reads a response body). The `try` leaves a dead `goto` after its `return`, the dead jump reaches the `match`'s join label with an empty operand stack, and the `areturn` after the join then underflows the verifier's stack (`Std.Rest`'s `jsonString` under `LYRIC_JVM_VIA_TIR=1`, found by the self-test batch with the switch on). An `if`, `match` or block whose type is `Never` now ends in the same unreachable marker a call of a `Never` function does, so the jumps after it are elided and the join is trimmed. The switch is opt-in, so no released build was affected.
