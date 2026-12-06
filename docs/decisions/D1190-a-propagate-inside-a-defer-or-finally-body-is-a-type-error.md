# D1190: a `?` inside a `defer` or `finally` body is T0234 (#9725)

Status: accepted; shipped.

## Context

D1092 made a `return` inside a `defer` or `finally` body a type error (T0234), and left `?` as a separate question for the repository owner (#9725). `e?` is an early return in the form of an operator: on `Err` or `None` it leaves the function. Inside a handler that has the same exit-replacement problem as `return` (the block runs while the function is already being left by a `return`, `break`, `continue` or an exception, and the `?` would swallow a panic in flight or discard the value another `return` was about to produce), and on dotnet the propagate lowering produced invalid IL there.

## Decision

The owner decided on 2026-12-06 that `e?` inside such a body is rejected, as `return` is.

1. The type checker reports **T0234** for a postfix `?` anywhere inside a `defer` block or a `finally` block, at any depth (`if`, `match` arms, loops, nested blocks, call arguments), at the block's span, once per block. No new diagnostic code: it is the same rule as D1092, with its own message naming the operator ("`?` cannot be used inside a `defer` block: it would return from the function ...").
2. A `?` inside a lambda declared in the block belongs to the lambda and is not reported, matching D1092's treatment of `return` in a nested lambda (the probe does not descend into lambda bodies). A `?` in a `try` or `catch` body is unaffected.
3. The message says what to write instead: match the `Result` or `Option` explicitly in the block, or compute it before the `defer` or `try` and use `?` after.
4. No source in the repository relied on it (checked over every `.l` file, compiler, stdlib and ecosystem libraries).

## Verification

`testdata/reject/` cases `propagate_in_defer`, `propagate_in_finally`, `propagate_in_defer_nested` (checked on dotnet and the JVM by `scripts/ci/reject-corpus.sh`); four `typechecker_self_test.l` cases (defer, finally, nested if, match and loop, and the accepted lambda, try and catch forms); docs/01 section 4.3, the book's control-flow chapter and appendix B.
