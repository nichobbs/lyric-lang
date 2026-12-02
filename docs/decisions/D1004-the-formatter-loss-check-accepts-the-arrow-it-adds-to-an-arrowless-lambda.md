# D1004 - The formatter's loss check accepts the arrow it adds to an arrowless lambda

**Status:** accepted, implemented in `Lyric.Fmt` (#9622, found by phase 4b, D984)

## Decision

`{ n = n + 1 }` and `{ -> n = n + 1 }` parse to the same parameterless `ELambda`, and the formatter writes the canonical `{ -> e }` (the form `{ () -> e }` is already written as, #8200). The loss check of `formatSourceChecked` compares the code-token sequences of input and output and refused the added `->` ("token 156 changed: `n` -> `->`"), so no file with an arrowless lambda could be formatted.

The comparison now drops a `->` that directly follows a `{` on both sides (`dropLambdaHeadArrow`, after `dropEmptyLambdaParens`). A `->` after a parameter list, in a paren-arrow lambda or anywhere else still compares token by token. The printer works from the AST and writes `{ ->` only for a lambda, so the normalisation cannot hide a change to a block.

## Tests

`fmt_self_test.l`: an arrowless lambda round-trips, formats as `{ -> e }` and is idempotent, also as a call argument; the loss check still refuses a changed arrow outside a brace lambda's head. `scripts/ci/jvm-via-tir/closures.l` keeps the arrowless spelling that exposed the abort on purpose: it is the case the fix covers, and `lyric fmt --write` over it now succeeds and writes `{ -> n = n + 1 }`.
