# D1092: a `return` inside a `defer` or `finally` body is T0234 (#9704)

Status: accepted; shipped.

## Context

#9704: on dotnet a `return` in a `defer` or `finally` body emitted invalid IL (a `ret` or an out-of-region branch inside a handler), and the TIR lowering refused it (D1080) so as not to add to that. The repository owner decided the language should reject it, in the family of T0130 (`break`/`continue`) and T0142 (`yield`), instead of giving it a meaning: the block runs while the function is already being left, and a `return` would replace that exit differently on each target (a panic in flight swallowed, another `return`'s value discarded).

## Decision

1. The type checker reports **T0234** for a `return` statement anywhere inside a `defer` block or a `finally` block, at any depth (`if`, `match` arms, loops, nested blocks), at the block's span. A `return` inside a lambda declared in the block belongs to the lambda and is not reported (the probe does not descend into lambda bodies, as the `yield` probe does). A `return` in a `try` or `catch` body is unaffected.
2. The message names the construct and why, and says what to write instead (compute the value before the `defer` or `try`, return it after).
3. No source in the repository relied on it (checked over every `.l` file).
4. `?` in such a block is not changed here: it is an early return in the form of an operator and is a separate question for the owner.

## Verification

`testdata/reject/` cases `return_in_defer`, `return_in_finally`, `return_in_defer_nested`, `return_in_finally_match` (checked on dotnet and the JVM by `scripts/ci/reject-corpus.sh`); four `typechecker_self_test.l` cases (defer, finally, nested if and match, and the accepted lambda, try and catch forms); docs/01 section 4.3, the book's control-flow chapter and appendix B.
