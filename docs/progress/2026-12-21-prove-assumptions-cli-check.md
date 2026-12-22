# prove --json assumptions: CLI-level check

Date: 2026-12-21

`scripts/ci/prove-assumptions.sh` runs `lyric prove` and `lyric prove --json` on
`examples/prove-assumptions/axiom` (one function calling an `@axiom` function
twice) and `examples/prove-assumptions/none` and checks the "taken as given
without proof" line, the `assumptions` object, and that an axiom is listed once
per caller and callee pair, at the position of its first call. It runs in the
`prove-proof-only-examples-with-z3` CI step. The earlier tests only covered the
mode checker's records, not the CLI output.

Writing a third example for `assume` found that `unsafe { }` blocks and
`assume(...)` do not type-check (#10258), so `assumptions.assumes` is empty in
every real run. docs/15 Appendix A.7 and the book now say it is reserved until
that is fixed.
