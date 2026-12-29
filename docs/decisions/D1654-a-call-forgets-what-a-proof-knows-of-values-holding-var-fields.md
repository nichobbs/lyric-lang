# D1654: a call forgets what a proof knows of values that hold `var` fields

Date: 2026-12-29
Refs: #10461, #8616 (docs/70 10.3)

`lyric prove` kept a record's field values across a call, so a callee that wrote a `var` field
(an `@axiom`, or a callee proved elsewhere) left the caller proving a stale value.

A call that is not a constructor, `assert`, `old` or a `@pure` function now gives every binding
whose type holds a record with a `var` field a new value, passed or not (aliases and globals can
reach it). A parameter of such a type behaves like `inout` in both a callee's and the proved
function's own `ensures:`. Precision is lost on purpose: a heap model is the alternative, and it
is not part of this change. `@pure` is trusted to write nothing, as before.

The new obligation is one of soundness, so proofs that relied on a `var` field surviving a call
must now state it in the callee's `ensures:` or mark the callee `@pure`.
