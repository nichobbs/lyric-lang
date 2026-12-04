# D1055: the JVM TIR lowering gives a `Unit` local no slot

Status: accepted (docs/70 phase 4b, part 6; #8613).

## Decision

A `val` or `var` of type `Unit` (`val r = note(xs, "a")`) lowers from TIR. The AST lowering keeps a `Unit` as a value in a slot (D271); the TIR lowering has none to keep, because a `Unit` expression leaves nothing on the stack and a `Unit` has no state. The local is recorded in `LCtx.unitLocals`: its initializer runs for its effects, an assignment to it runs the assigned expression and stores nothing, and a read of it leaves nothing, as every other `Unit` expression. A `Unit` local a lambda captures still falls back (a captured local with no slot), which the AST path alone can express until captures know the case.

The fixture `scripts/ci/jvm-via-tir/unitlocals.l` runs through both paths in `jvm-via-tir-e2e.sh`, and `collfallbacks.l` no longer expects a fallback for it.
