# D1064 - A JVM `try` with a Unit body discards the value a catch arm ends in

**Status:** shipped (#9069 item 4)

## Decision

`try { unitCall() } catch Bug as b { list.add(x) }` was rejected on the JVM with `J004` (type-checker gap #2042): the try body yields no value, while the arm's trailing call is a JVM method returning `boolean`, so the join type was decided by the arm and the body's edge was a valueless fall-through. The checker types the `try` by its body (Unit; T0067 already rejects the reverse mismatch), so the arm's value is an artifact of the call lowering and only a Unit context can read it.

`discardValuesOfUnitTry` (`jvm/codegen/05_stmts.l`) runs on the buffered catch arms of `lowerTryCatchExpr` and `lowerTryCatchFinallyExpr`: when the try body yields Unit and can fall through, every non-terminating arm that ends in a value gets the width-correct discard (`discardValue`) and becomes a Unit arm, so the join is void. A try body that yields a value, or cannot fall through (a trailing `panic`), keeps the join type the arms decide, so the existing `J004` for a Unit catch arm beside a value body is unchanged.

## Consequences

`lyric-compiler/lyric/unit_try_value_catch_self_test.l` covers the shape in a branch, a loop body and a match arm, and runs on dotnet and the JVM in CI (the JVM build passes it through the AST path and `--via-tir`). The TIR path (`Jvm.TirLower`, D938) lowers `try` from typed nodes and does not emit `J004`.
