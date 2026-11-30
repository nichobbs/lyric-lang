//! Std.Task tests — cancellation tokens, cancellable delay, and (as of
//! #5329's fix) `Std.Task.Scope` structured-concurrency spawn/join. Runs
//! unmodified on both targets (`lyric run lyric-stdlib/tests/task_tests.l`
//! and `lyric run --target jvm lyric-stdlib/tests/task_tests.l`):
//! `Std.Task`'s public surface is identical on `_kernel/task.l` (.NET) and
//! `_kernel_jvm/task.l` (JVM), per D119. Every test below passes on both
//! targets and is wired into CI.
//!
//! `testScopeNormalCompletionRunsEveryChild` and
//! `testScopeWithNoChildrenCompletesImmediately` were split out into
//! `task_scope_known_failures_tests.l` (#5325) pending issue #5329's fix
//! (`scopeSpawn`/`awaitAll` never actually ran a spawned closure on
//! `--target dotnet`, and a separate null-dereference hit the empty-scope
//! case on both targets). Both now pass on both targets and are merged
//! back here per that file's own stated exit condition.
//!
//! `task_scope_known_failures_tests.l` still carries ONE remaining case
//! (`testScopeSiblingObservesCancelOnFault`) — that one tests D119 slice
//! S3's eager sibling-cancel-on-fault, a SEPARATE, not-yet-shipped feature
//! (never part of #5329's own bug list) that passes on `--target jvm`
//! today but not yet on `--target dotnet`; see that file's header and
//! `_kernel/task.l`'s module doc ("D119 slice S3", bugs (1)/(2)) for why.
package Std.Task.Tests

import Std.Core
import Std.Collections
import Std.String as Str
import Std.Task
import Std.Testing
import Std.Time

func testNoCancellationNeverCancelled(): Unit {
  val tok = noCancellation()
  assertFalse(isCancelled(tok), "noCancellation() token is never cancelled")
}

func testCancelSourcePropagatesToPriorToken(): Unit {
  val src = makeCancelSource()
  val tok = sourceToken(src)
  assertFalse(isCancelled(tok), "fresh source's token starts uncancelled")
  cancelSource(src)
  assertTrue(isCancelled(tok), "cancelling the source is observed through a token taken beforehand")
}

func testCancelSourceIsIdempotent(): Unit {
  val src = makeCancelSource()
  cancelSource(src)
  cancelSource(src)
  assertTrue(isCancelled(sourceToken(src)), "a second cancelSource call is a harmless no-op")
}

func testThrowIfCancelledPanicsOnceCancelled(): Unit {
  val src = makeCancelSource()
  val tok = sourceToken(src)
  cancelSource(src)
  assertPanics("throwIfCancelled panics once the source is cancelled", { -> throwIfCancelled(tok) })
}

func testThrowIfCancelledIsSilentOtherwise(): Unit {
  val tok = noCancellation()
  // Must not panic; a bare call is the assertion.
  throwIfCancelled(tok)
}

func testDelayElapsesRoughlyRequestedDuration(): Unit {
  val start = monotonicNanos()
  val r = await delay(200)
  val elapsedMs = (monotonicNanos() - start) / 1000000i64
  assertTrue(elapsedMs >= 150i64, "delay(200) blocks for at least ~150ms (elapsed=" + toString(elapsedMs) + "ms)")
}

func testDelayWithCancelPanicsWhenAlreadyCancelled(): Unit {
  val src = makeCancelSource()
  val tok = sourceToken(src)
  cancelSource(src)
  assertPanics(
    "delayWithCancel panics promptly when the token is already cancelled",
    { -> val r = await delayWithCancel(5000, tok) }
  )
}

func testMakeCancelSourceTimeoutEventuallyCancels(): Unit {
  val src = makeCancelSourceTimeout(50)
  val tok = sourceToken(src)
  assertFalse(isCancelled(tok), "a fresh deadline source hasn't elapsed yet")
  val r = await delay(200)
  assertTrue(isCancelled(tok), "the token reports cancelled once the deadline has passed")
}

// Regression test for #5330: installToken/currentToken crashed on .NET on
// their very first call in a process (NullReferenceException) because the
// ambient `AsyncLocal<object>` erasure reads `null` before anything is ever
// installed, and the MSIL backend's STVar-return unboxing
// (`emitGenericExternMember` in `msil/codegen.l`) unconditionally emitted
// `unbox.any` against that `null` reference. This MUST be the first ambient-
// token call in the file (and process) to exercise the original crash: prior
// to the fix, this call panicked with NullReferenceException on .NET before
// ever reaching `assertFalse`.  See `docs/03-decision-log.md` D-progress-621
// for the related #5320 (JVM-only) writeup this test was withheld pending.
func testInstallTokenFirstCallDoesNotCrash(): Unit {
  val previous = installToken(noCancellation())
  assertFalse(
    isCancelled(previous),
    "the ambient slot's initial (never-installed) value is the never-cancelled default"
  )
  restoreToken(previous)
}

func testInstallTokenRoundTripsAndRestores(): Unit {
  val outer = installToken(noCancellation())
  assertFalse(hasAmbient(), "installing noCancellation() leaves the ambient slot at its non-cancellable default")
  val src = makeCancelSource()
  val tok = sourceToken(src)
  val previous = installToken(tok)
  assertTrue(hasAmbient(), "installToken sets the ambient slot to a cancellable token")
  assertFalse(isCancelled(previous), "installToken returns the slot's PRIOR value, unchanged by the new install")
  restoreToken(previous)
  assertFalse(hasAmbient(), "restoreToken puts the prior (non-cancellable) token back")
  restoreToken(outer)
}

// Regression test for #5329 (bug 1, the biggest of the reported failures):
// `Task.Run(Action[, CancellationToken])`'s delegate never invoked the
// passed closure on `--target dotnet` — a lambda literal passed directly to
// a stdlib function's `() -> Unit`-typed parameter built a `Func<object>`
// delegate instead of the `System.Action` that parameter's own signature
// requires, so `Task.Run` silently never ran it. Fixed in `Msil.Codegen`
// (ELambda's `returnsVoid` + `registerStdlibFunc`/`registerRestoredFunc`).
func testScopeNormalCompletionRunsEveryChild(): Unit {
  val sc = makeScope()
  var a = 0
  var b = 0
  scopeSpawn(sc, { -> a = 1 })
  scopeSpawn(sc, { -> b = 2 })
  val r = await awaitAll(sc)
  cancelScope(sc)
  disposeScope(sc)
  assertEqualInt(a, 1, "first scopeSpawn'd action ran")
  assertEqualInt(b, 2, "second scopeSpawn'd action ran")
}

// Regression test for #5329 (bug 5): `awaitAll` on a scope with zero
// spawned children null-dereferenced on both targets.
func testScopeWithNoChildrenCompletesImmediately(): Unit {
  val sc = makeScope()
  val r = await awaitAll(sc)
  cancelScope(sc)
  disposeScope(sc)
}

// `scopeSpawn` starts the action at once on both targets (the thread pool
// on dotnet, a virtual thread on the JVM), not when `awaitAll` is called:
// a caller that never joins, such as a UI host running a session's
// effects, still gets its actions run.  The JVM kernel used to hold every
// action until `awaitAll`.
func testScopeSpawnStartsBeforeAwaitAll(): Unit {
  val sc = makeScope()
  val ran: List[Int] = newList()
  scopeSpawn(sc, { -> ran.add(1) })
  var waited = 0
  while ran.count == 0 and waited < 10000 {
    sleepMillis(10)
    waited = waited + 10
  }
  assertEqualInt(ran.count, 1, "the action ran without awaitAll")
  val r = await awaitAll(sc)
  cancelScope(sc)
  disposeScope(sc)
}

// A scope drops its finished children when it next spawns, so a long-lived
// scope that never joins (a UI session running its effects) does not keep
// one task or thread per action it has ever run (#7876).
func testScopeDropsFinishedChildren(): Unit {
  val sc = makeScope()
  val ran: List[Int] = newList()
  // One action at a time, each waited for, so the list is never written
  // from two threads at once.
  var k = 0
  var waited = 0
  while k < 20 and waited < 10000 {
    scopeSpawn(sc, { -> ran.add(1) })
    k = k + 1
    while ran.count < k and waited < 10000 {
      sleepMillis(5)
      waited = waited + 5
    }
  }
  assertEqualInt(ran.count, 20, "all twenty actions ran")
  // Each spawn prunes the children finished by then; keep spawning no-ops
  // until the earlier twenty have been dropped.
  var tries = 0
  while scopePendingCount(sc) > 1 and tries < 200 {
    sleepMillis(10)
    scopeSpawn(sc, { -> () })
    tries = tries + 1
  }
  assertTrue(scopePendingCount(sc) <= 1, "finished children are dropped")
  val r = await awaitAll(sc)
  cancelScope(sc)
  disposeScope(sc)
}

// Pruning finished children keeps the first failure: `awaitAll` still
// reports a child that failed before later spawns dropped the others.
func testScopeKeepsFailureAcrossPruning(): Unit {
  val sc = makeScope()
  scopeSpawn(sc, { -> panic("first child failed") })
  sleepMillis(50)
  var k = 0
  while k < 5 {
    scopeSpawn(sc, { -> () })
    sleepMillis(10)
    k = k + 1
  }
  var reported = ""
  try {
    val r = await awaitAll(sc)
  } catch Bug as b {
    reported = b.message
  }
  cancelScope(sc)
  disposeScope(sc)
  assertTrue(Str.contains(reported, "first child failed"), "awaitAll reports the failure, got: " + reported)
}

// ─── runWithin (#7461, D-progress-1021) ────────────────────────────────────────
// A real, preemptive per-target bound: `Task.Run`/`Task.Wait(int)` on
// `--target dotnet`, a daemon `Thread` joined with `Thread.join(long)` on
// `--target jvm`. Every case below is asserted identically on both targets.
record RunWithinPoint {
  x: Int
  y: Int
}

func testRunWithinCompletesWithinBudget(): Unit {
  val result = runWithin(5000, { -> 42 })
  match result {
    case Some(v) -> assertEqualInt(v, 42, "a fast closure completes and returns Some(result)")
    case None -> assertTrue(false, "a fast closure must not time out")
  }
}

func testRunWithinReturnsStringResult(): Unit {
  val result = runWithin(5000, { -> "hello" })
  match result {
    case Some(v) -> assertEqual(v, "hello", "runWithin threads a String result through unchanged")
    case None -> assertTrue(false, "a fast closure must not time out")
  }
}

func testRunWithinReturnsRecordResult(): Unit {
  val result = runWithin(5000, { -> RunWithinPoint(x = 1, y = 2) })
  match result {
    case Some(p) -> {
      assertEqualInt(p.x, 1, "runWithin threads a record result's field x through unchanged")
      assertEqualInt(p.y, 2, "runWithin threads a record result's field y through unchanged")
    }
    case None -> assertTrue(false, "a fast closure must not time out")
  }
}

func testRunWithinTimesOutOnAHangingClosure(): Unit {
  val result = runWithin(50, { -> sleepMillis(2000); 1 })
  match result {
    case Some(v) -> assertTrue(false, "a closure exceeding the budget must time out (got Some)")
    case None -> assertTrue(true, "a closure exceeding the budget reports None on timeout")
  }
}

// `timeoutMs == 0` must never call the JVM kernel's `Thread.join(0)`, whose
// JDK semantics mean "wait forever," not "don't wait" — this asserts a zero
// budget behaves as an immediate, un-joined check instead.
func testRunWithinZeroTimeoutDoesNotWaitForever(): Unit {
  val result = runWithin(0, { -> sleepMillis(2000); 1 })
  match result {
    case Some(v) -> assertTrue(false, "a zero budget must not wait for a slow closure (got Some)")
    case None -> assertTrue(true, "a zero budget reports None immediately")
  }
}

// A deadline source never reads as cancelled before its deadline on the
// monotonic clock (#9419): the BCL's own timer runs on a millisecond tick
// clock and fires up to a few ms early. 2000 sources with deadlines of 5 to
// 29 ms are armed together, then swept every millisecond; each source's
// elapsed time is taken from a clock read before it was created, so the
// sweep's own latency can only make the observed time later, never earlier.
func testDeadlineNeverFiresEarly(): Unit {
  val total = 2000
  val sources: List[CancellationTokenSource] = newList()
  val starts: List[Long] = newList()
  val deadlinesMs: List[Int] = newList()
  var i = 0
  while i < total {
    val ms = 5 + (i % 25)
    starts.add(monotonicNanos())
    deadlinesMs.add(ms)
    sources.add(makeCancelSourceTimeout(ms))
    i = i + 1
  }
  var pending = total
  var early = 0
  var worstEarlyUs = 0i64
  val seen: List[Bool] = newList()
  i = 0
  while i < total {
    seen.add(false)
    i = i + 1
  }
  val giveUp = monotonicNanos() + 30000000000i64
  while pending > 0 and monotonicNanos() < giveUp {
    var j = 0
    while j < total {
      if not seen[j] and isCancelled(sourceToken(sources[j])) {
        val observed = monotonicNanos()
        seen[j] = true
        pending = pending - 1
        val deadlineNanos = starts[j] + deadlinesMs[j].toLong() * 1000000i64
        if observed < deadlineNanos {
          early = early + 1
          val earlyUs = (deadlineNanos - observed) / 1000i64
          if earlyUs > worstEarlyUs {
            worstEarlyUs = earlyUs
          }
        }
      }
      j = j + 1
    }
    sleepMillis(1)
  }
  var k = 0
  while k < total {
    disposeSource(sources[k])
    k = k + 1
  }
  assertEqualInt(pending, 0, "every deadline source was cancelled")
  assertEqualInt(
    early,
    0,
    "no source read as cancelled before its deadline (worst " + worstEarlyUs.toString() + " us early)"
  )
}

func testCancelledDeadlineSourceStaysCancelled(): Unit {
  val src = makeCancelSourceTimeout(60000)
  val tok = sourceToken(src)
  assertFalse(isCancelled(tok), "a long deadline has not elapsed")
  cancelSource(src)
  assertTrue(isCancelled(tok), "cancelSource cancels a deadline source at once")
  disposeSource(src)
}

func testNonPositiveDeadlineIsAlreadyElapsed(): Unit {
  val src = makeCancelSourceTimeout(0)
  assertTrue(isCancelled(sourceToken(src)), "a zero deadline reads as cancelled at once")
  disposeSource(src)
}

// `delay` never returns before the requested time on the monotonic clock.
func testDelayNeverReturnsEarly(): Unit {
  var early = 0
  var i = 0
  while i < 600 {
    val ms = 3 + (i % 10)
    val start = monotonicNanos()
    val r = await delay(ms)
    if monotonicNanos() - start < ms.toLong() * 1000000i64 {
      early = early + 1
    }
    i = i + 1
  }
  assertEqualInt(early, 0, "no delay ended before its duration")
}

// `runWithin` never reports a timeout before its budget has elapsed.
func testRunWithinNeverTimesOutEarly(): Unit {
  var early = 0
  var i = 0
  while i < 100 {
    val ms = 3 + (i % 10)
    val start = monotonicNanos()
    val r = runWithin(ms, { -> sleepMillis(60); 1 })
    if monotonicNanos() - start < ms.toLong() * 1000000i64 {
      early = early + 1
    }
    i = i + 1
  }
  assertEqualInt(early, 0, "no runWithin timeout was reported before its budget")
}

// `disposeSource` racing a deadline tick must never take the process down: the
// tick re-arms on a timer thread and reads the stop source being disposed.
func testDisposeRacingDeadlineTicks(): Unit {
  var i = 0
  while i < 3000 {
    val src = makeCancelSourceTimeout(2 + (i % 3))
    if i % 2 == 0 {
      sleepMillis(1)
    }
    disposeSource(src)
    i = i + 1
  }
  val d = await delay(10)
  assertTrue(true, "disposing deadline sources while their ticks fire does not crash")
}

func panicIntoRunWithin(): Int {
  panic("runWithin panic test: boom")
}

// A panic inside `f`, once observed before the deadline, is re-raised on the
// calling thread — `runWithin` itself panics, exactly as a direct call to
// `f()` would (panics are never silently swallowed).
func testRunWithinPropagatesAPanicObservedBeforeTheDeadline(): Unit {
  assertPanicsWith(
    "a panic inside f propagates through runWithin when observed before the deadline",
    "runWithin panic test: boom",
    { -> val _ = runWithin(5000, panicIntoRunWithin) }
  )
}

func main(): Int {
  testNoCancellationNeverCancelled()
  testInstallTokenFirstCallDoesNotCrash()
  testInstallTokenRoundTripsAndRestores()
  testCancelSourcePropagatesToPriorToken()
  testCancelSourceIsIdempotent()
  testThrowIfCancelledPanicsOnceCancelled()
  testThrowIfCancelledIsSilentOtherwise()
  testDelayElapsesRoughlyRequestedDuration()
  testDelayWithCancelPanicsWhenAlreadyCancelled()
  testMakeCancelSourceTimeoutEventuallyCancels()
  testScopeNormalCompletionRunsEveryChild()
  testScopeWithNoChildrenCompletesImmediately()
  testScopeSpawnStartsBeforeAwaitAll()
  testScopeDropsFinishedChildren()
  testScopeKeepsFailureAcrossPruning()
  testRunWithinCompletesWithinBudget()
  testRunWithinReturnsStringResult()
  testRunWithinReturnsRecordResult()
  testRunWithinTimesOutOnAHangingClosure()
  testRunWithinZeroTimeoutDoesNotWaitForever()
  testRunWithinPropagatesAPanicObservedBeforeTheDeadline()
  testDeadlineNeverFiresEarly()
  testCancelledDeadlineSourceStaysCancelled()
  testDisposeRacingDeadlineTicks()
  testNonPositiveDeadlineIsAlreadyElapsed()
  testDelayNeverReturnsEarly()
  testRunWithinNeverTimesOutEarly()
  println("task tests: ok")
  return 0
}
