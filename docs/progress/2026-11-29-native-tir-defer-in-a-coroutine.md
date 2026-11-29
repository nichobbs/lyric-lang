# The native TIR lowering takes `defer` in a coroutine (docs/70 phase 4a, D894)

## What shipped

- `lowerStmt` in `llvm_tir.l` registers `TsDefer` in every function; the "a defer in a coroutine" fallback is gone.
- `scripts/ci/native-via-tir/deferasync.l` and its section in `native-via-tir-e2e.sh`: the AST-vs-TIR comparison, the pinned output, no fallback, and an AddressSanitizer run.
- `defer_self_test.l`: three `async` cases (fall-off, early `return`, an awaiting block), run on dotnet and the JVM.
- D878's stated reason for the fallback is corrected in D894.
