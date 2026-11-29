# The native TIR lowering takes `defer` in a coroutine (docs/70 phase 4a, D894)

## What shipped

- `lowerStmt` in `llvm_tir.l` registers `TsDefer` in every function; the "a defer in a coroutine" fallback is gone.
- `scripts/ci/native-via-tir/deferasync.l` and its section in `native-via-tir-e2e.sh`: the AST-vs-TIR comparison, the pinned output, no fallback, and an AddressSanitizer run.
- `defer_self_test.l`: three `async` cases (fall-off, early `return`), run on dotnet and the JVM.
- D878's stated reason for the fallback is corrected in D894.
- The function assembler keeps one alloca per slot name, because a deferred block lowered at several exits declares its locals again.
- Found: an `await` inside a `defer` block of an async function fails on dotnet (#9502).
