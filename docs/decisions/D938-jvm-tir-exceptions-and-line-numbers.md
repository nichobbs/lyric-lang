# D938: `try`/`catch`, `throw`, `var` without an initializer and the line number table on the JVM TIR path (docs/70 phase 4b, slice 7)

Status: accepted; shipped. Slice 7 of the plan of D930.

## Decision

1. **`try { } catch E { }` as a statement**: the body is bracketed by two labels, each clause has a handler label entered with the exception on the stack, which it stores into the binding's slot (typed `Throwable`) or pops, and ends by jumping past the other handlers; one `LTryCatch` per clause records the exception-table entry. `Bug` and `Exception` catch `Throwable`, as the AST lowering has them (`catchClassJvm`); any other catch type, a `try` without a `catch` and a `finally` stay on the AST path, which replays a `finally` at every exit (`replayDefers`). `throw e` of a `TException` is `athrow`; `Ty::TException` is `Throwable`.

2. **`panic(msg)`** is `new RuntimeException(msg)` and `athrow`, as `emitPanicFromStack` has it.

3. **`e.message` and `e.typeName`** of a caught exception are lowered as the AST lowering has them: a null `getMessage()` falls back to `toString()` (a Lyric `String` is never null), and the type name is `getClass().getSimpleName()`. A call whose result type is `Never` is followed by a trap, so a return after it finds no empty stack.

3b. **A `var` with no initializer** takes the zero of its JVM type (`0`, `false`, `null`), as the AST lowering does.

4. **Statements carry their line**: each statement the user wrote gets an `LLineMarker` (docs/63 band B2) from its span, and a statement a pass made (`isNoSourceSpan`, `isGeneratedSpan`) gets none, exactly as the AST lowering's `lowerStmt` decides, so a stack trace through a TIR-lowered function names the same lines (`jvm-line-numbers`).

## Verification

`scripts/ci/jvm-via-tir/control.l` (a division that throws and is caught, a `panic` caught as `Bug`, `try` inside a loop) is built both ways by `jvm-via-tir-e2e.sh`.
