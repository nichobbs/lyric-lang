# D1089: a `defer` block that awaits runs after its region, with the way the region was left pending (docs/70 phase 4c part 5, #9502)

Status: accepted; shipped.

## Context

`defer D; rest` lowers as `try { rest } finally { D }`, and the CLR cannot suspend a state machine inside a `finally` handler, so an `await` in `D` produced `InvalidProgramException` (and, in the AST lowering, a T0120 pre-scan mismatch). docs/01 section 4.3: a deferred block runs on every way out, including an exception unwind, on dotnet and the JVM. The JVM lowering is synchronous and native passes `scripts/ci/native-via-tir/deferasync.l`; the TIR lowering matches both.

## Decision

1. **Pending-exception shape.** When the deferred block of a `defer` in an async function contains an `await`, `Msil.TirLower.lowerPendingDefer` lowers `try { rest } catch (Exception ex) { pending = ex }` and then `D` outside any protected region (awaits are legal there). A `kind` local says how the region was left: 0 ran to its end, 1 an exception, 2 a `return`, 3 and up a `break` or `continue` (the region records each distinct target). After `D` the lowering continues that way: it rethrows the exception, leaves to the epilogue or an outer pending region for a `return` (the value is stashed before the region is left), or re-emits the jump, which crosses further regions the same way.
2. **Which jumps cross.** `return` crosses every region; `break` and `continue` cross the regions entered at or below the target loop's depth (`emitJump`).
3. **Locals.** `kind` and the exception live across `D`'s suspensions, so they are state-machine fields like any other local that is stored before an await and read after it; Pass 1 reserves three fields per such `defer` (`countSpillsStmt`).
4. **The AST lowering refuses.** Counting `D`'s awaits in the pre-scan would otherwise let the AST path emit invalid IL, so `lowerStmtsFromMsil` and the value-block variant panic with `an await in a defer block of an async function is lowered only from TIR` (T0120). The program compiles with `--via-tir`. A `return`, `break` or `continue` inside the deferred block is #9704 and D1080's territory and is not changed here.

## Verification

`scripts/ci/msil-via-tir/asyncs_defer_await.l`: await in a defer body with an early `return`, falling off the end, two defers in declaration order, `break` and `continue` through a defer in a loop, a nested defer with `return`, and a panic that propagates after the deferred await ran; ilverify-clean; `msil-via-tir-e2e.sh` checks the AST build is refused with the diagnostic and the TIR build prints the specified output.
