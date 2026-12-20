# D1079: the MSIL TIR lowering lowers defer as a finally over the rest of the block, and a scope without a handle as its body (docs/70 phase 4c part 3)

Status: accepted; shipped. Builds on D1078.

## Decision

1. **`defer`.** A block is lowered by `lowerBlockFrom(stmts, start, tail)`. At a `TsDefer` the rest of the block (the statements after it and the tail) becomes the body of a protected region whose `finally` is the deferred block, as `lowerStmtsFromMsil` does on the AST path. The deferred block therefore runs on fall-off, `return` (through D1078's epilogue), `break`/`continue` (`leave`) and an exception, and several defers nest so they run last-in first-out. A block with a value stashes its tail value in a local before the `leave` and loads it after the `finally`.
2. **`scope { }` without a handle** lowers as its body, as the AST path does on MSIL's synchronous model (D119/D120). A scope with a handle binding, `spawn` and `await` stay fallbacks until the async slice.

## Verification

`scripts/ci/msil-via-tir/defer.l`: two defers (order), early return, `break` out of a loop with a defer, a defer that runs on panic, defer with try. Run both ways by `msil-via-tir-e2e.sh` (6 of 6 lowered, identical output) and `make ilverify`.
