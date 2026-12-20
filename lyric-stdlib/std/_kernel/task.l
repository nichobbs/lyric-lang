//! std/task.l — Async task primitives + cancellation tokens.
//!
//! Phase C / D-progress-068.  Wraps the BCL's
//! `System.Threading.Tasks.Task`,
//! `System.Threading.CancellationTokenSource`, and
//! `System.Threading.CancellationToken` so Lyric programs can
//! thread cancellation through their async chains.
//!
//! Cooperative semantics: an awaited operation only honours
//! cancellation if it accepts a token (e.g. `delayWithCancel(ms,
//! token)` instead of `delay(ms)`).  A cancelled token causes
//! `Task.Delay` and friends to throw `OperationCanceledException`
//! at the suspend's resume point; the user's `try { ... } catch
//! Exception { ... }` traps it.  Real `OperationCanceled`
//! distinguishability is a Phase 4 follow-up.
//!
//! Structured concurrency lives in `withScope` / `withTimeout`
//! (separate combinators in this module): each creates a fresh
//! source, runs the user closure, and disposes the source on
//! exit so spawned children don't leak.
//!
//! Group C / D-progress-stdlib-expand (2026-05):
//!   - `extern type Scope = "Lyric.Stdlib.LyricTaskScope"` retired.
//!     `Scope` is now a native Lyric `protected type` backed by a
//!     `CancellationTokenSource` + `List[Task]`.  `TaskScopeHost`
//!     statics are replaced by thin Lyric wrapper functions calling
//!     the protected type's entry/func methods.
//!
//! D119 slice S3 (sibling-cancel-on-first-fault) — investigated, NOT
//! shipped; the module remains as before (`awaitAll` propagates the first
//! fault via `Task.WhenAll`; there is no eager cross-sibling cancel).  Three
//! independent, pre-existing MSIL-backend bugs were found while attempting
//! this, each confirmed with a standalone repro outside `Std.Task` (so none
//! of them are specific to this module):
//!
//!   1. `Task.ContinueWith(Action<Task>)` can never bind: Lyric closures
//!      erase every generic delegate type argument to `System.Object`
//!      (Epic #1877's closure ABI), so a `(Task) -> Unit` handler always
//!      presents as `Action<Object>` at the call site — never
//!      `Action<Task>` — and no BCL `ContinueWith` overload matches;
//!      both the metadata auto-FFI resolver and the table-driven
//!      `@externTarget` resolver fall back to a guessed signature that
//!      throws `MissingMethodException` at runtime. **Still open** — not
//!      part of #5329's own fixed scope (a different, generic-erasure
//!      family of gap, unrelated to (3) below).
//!   2. An alternative using `Task.GetAwaiter().OnCompleted(Action)`
//!      (a *non-generic*, arity-0 delegate — the one shape already proven
//!      to bind, per (3) below) compiles the call correctly, but as soon
//!      as any closure appears in a function that also calls
//!      `GetAwaiter`/`OnCompleted`, the whole compilation unit's MSIL
//!      lowering panics: `Msil.Lowering: MNewobjByName could not resolve
//!      .ctor for type '<pkg>.__Closure_N'` — the closure class's own
//!      TypeDef/`.ctor` registration is not visible by the time lowering
//!      reaches it.  Reproduced with a `() -> Unit` local closing only
//!      over a `Task` and a `protected type` value (never over another
//!      closure), so this is not the generic-erasure issue from (1) — it
//!      is a second, independent gap in closure-class registration
//!      ordering when `TaskAwaiter`/`GetAwaiter` participate. **Still
//!      open** — not exercised by `scopeSpawn`'s shipped implementation
//!      (which uses `Task.Run`, not `GetAwaiter`/`OnCompleted`).
//!   3. **FIXED (issue #5329, bug 1).** Even the *existing*, already-shipped
//!      `Task.Run(Action[, CancellationToken])` binding used by
//!      `scopeSpawn` below never actually invoked the passed closure on
//!      this backend — confirmed with a minimal repro with no dependency
//!      on this file at all (`taskRunPlain({ -> println(...) }); t.Wait()`
//!      printed nothing and returned immediately). Root cause: a lambda
//!      literal passed *directly* to a REGULAR (non-`@externTarget`)
//!      function's `() -> Unit`-typed parameter built a `Func<object>`
//!      delegate instead of `System.Action` — the parameter's OWN
//!      MethodDef signature (`typeExprToMsilCtx`'s unconditional
//!      `TFunction` rule, Epic #1877 Phase 3) already committed to
//!      `System.Action`, but the ELambda call-site codegen's
//!      `returnsVoid` check only consulted the map populated for
//!      `@externTarget` delegate-bridging targets, falling through to a
//!      hardcoded "every lambda returns object" default for everything
//!      else. `Task.Run(Action, CancellationToken)` pattern-matches its
//!      `action` parameter's *runtime* type before invoking it; a
//!      `Func<object>` value stored through a statically-`Action`-typed
//!      slot fails that match silently (no exception — raw
//!      `ldftn`+`newobj`/`call` never verifies delegate-vs-target-method
//!      compatibility at this level) and the spawned closure's body
//!      simply never runs, while the returned `Task` completes
//!      `RanToCompletion` immediately. Fixed in `Msil.Codegen` (the
//!      `ELambda` arm's `returnsVoid` computation, plus
//!      `registerStdlibFunc`/`registerRestoredFunc` — neither populated
//!      the maps the fix reads from for a cross-assembly stdlib/restored
//!      function call, only the in-bundle same-source-tree path did).
//!      `Scope.scopeSpawn`/`awaitAll` now run spawned closures correctly
//!      on `--target dotnet`; `lyric-stdlib/tests/task_scope_known_failures_tests.l`'s
//!      `testScopeNormalCompletionRunsEveryChild` and
//!      `testScopeWithNoChildrenCompletesImmediately` cases were merged
//!      back into `task_tests.l` and wired into CI on both targets.
//!      D119 slice S3 itself remains unshipped — it also needs (1) and/or
//!      (2) above, which this fix does not touch.
//!
//! What *did* ship from this investigation: `await` on any extern-declared
//! `Task`-typed value (`delay`, `delayWithCancel`, `awaitAll` below) did not
//! actually suspend/block at all before this change — `isTaskTypeMsil`
//! compared the awaited expression's TypeRef row against the compiler's own
//! eagerly-registered `cctx.trTask`/`cctx.trTask1` rows, which are never
//! seeded into the `ffiTypeRefs` cache `extern type Task = "System.Threading
//! .Tasks.Task"` interns through, so the two never matched and `await`
//! silently fell through to the "already-resolved" pass-through branch
//! (verified with `await delay(3000)`: ~0.9s total runtime before the fix,
//! ~3.9s after).  Fixed in `Msil.Codegen.isTaskTypeMsil`
//! (`lyric-compiler/msil/codegen.l`) by also recognizing a TypeRef cached
//! under the matching FFI key.  This is a real, load-bearing fix
//! independent of the three items above — every `Std.Task` consumer that
//! `await`s a `Task` value now actually waits.
//!
//! Group D1 / D-progress-stdlib-expand (2026-05):
//!   - `@externTarget("Lyric.Stdlib.AmbientSlot.Slot")` retired.
//!     The ambient `AsyncLocal[CancellationToken]` slot is now
//!     declared with `@asyncLocal val __ambientSlot` so the emitter
//!     synthesises the static `AsyncLocal<T>` field + `.cctor` init
//!     directly on this package's program type.
@runtime_checked
@io
package Std.Task

import Std.Core
import Std.Errors
import Std.CollectionsHost
import Std.TimeHost

@axiom("System.Threading.Tasks.Task is safe to use from several threads at once, as its .NET documentation states")
@sendable
extern type Task = "System.Threading.Tasks.Task"

@axiom("System.Threading.CancellationToken is safe to use from several threads at once, as its .NET documentation states")
@sendable
extern type CancellationToken = "System.Threading.CancellationToken"

@axiom("System.Threading.CancellationTokenSource is safe to use from several threads at once, as its .NET documentation states")
@sendable
extern type BclCancellationTokenSource = "System.Threading.CancellationTokenSource"

@axiom("System.Threading.Tasks.TaskCompletionSource is safe to use from several threads at once, as its .NET documentation states")
@sendable
extern type TaskCompletionSource = "System.Threading.Tasks.TaskCompletionSource"

extern type AsyncLocal[T] = "System.Threading.AsyncLocal`1"

// =====================================================================
// Construction helpers.
// =====================================================================
/// A token that's never cancelled — equivalent to
/// `CancellationToken.None` in the BCL.  Use as the "no
/// cancellation requested" sentinel when an API requires a
/// token but the caller has no source.
@experimental
pub func noCancellation(): CancellationToken {
  CancellationToken.None
}

/// A cancellation source: the BCL source `inner` that tokens observe, plus,
/// for a deadline source, the source `driverStop` that ends the deadline
/// timer chain (`armDeadlineTick`) when the source is cancelled or disposed.
@experimental
pub record CancellationTokenSource {
  inner: BclCancellationTokenSource
  driverStop: Option[BclCancellationTokenSource]
}

/// Create a fresh `CancellationTokenSource`.  Pass its token
/// (`source.token()`) into cancellable async operations; call
/// `source.cancel()` when you want them to abort.  Sources own
/// unmanaged resources — wrap usage in `defer { source.dispose()
/// }` or use `withScope` for automatic cleanup.
@experimental
pub func makeCancelSource(): CancellationTokenSource {
  CancellationTokenSource(inner = BclCancellationTokenSource.new(), driverStop = None)
}

// `Cancel` and `Dispose` throw once their source was disposed, which a timer
// callback that lost the race with `disposeSource` must not turn into a fault.
func cancelQuietly(target: in BclCancellationTokenSource): Unit {
  try {
    target.Cancel()
  } catch Exception {
    val _ = 0
  }
}

func disposeQuietly(source: in BclCancellationTokenSource): Unit {
  try {
    source.Dispose()
  } catch Exception {
    val _ = 0
  }
}

@axiom("System.Threading.CancellationTokenRegistration is a plain value the BCL hands back from Register")
extern type CancellationTokenRegistration = "System.Threading.CancellationTokenRegistration"

/// `CancellationToken.Register(Action)` — run `action` when the token is
/// cancelled, at once (on the caller) if it already is.  The `Action`
/// parameter is bridged through `@externTarget` (D122); the hint is needed
/// because a delegate parameter cannot be metadata-scored (F0027).
@externInstance
@externTarget("System.Threading.CancellationToken.Register")
func tokenRegister(token: in CancellationToken, action: in () -> Unit): CancellationTokenRegistration = ()

// The BCL's own timers (`CancellationTokenSource(int)`, `Task.Delay`,
// `Task.Wait(int)`) run on a millisecond tick clock and can fire up to a few
// milliseconds before the deadline as the monotonic clock measures it
// (#9419).  Every timer here (a deadline source, `delay`, `delayWithCancel`)
// therefore arms a BCL timer (`tick`) only as a wake-up: when it fires,
// `onDeadline` runs only if the monotonic clock shows `deadlineNanos` has
// passed, and otherwise a fresh tick is armed for what is left.  Cancelling
// `stop` (the timer's owner was cancelled or disposed first) disposes the
// pending tick, which stops its timer, and ends the chain; nothing holds a
// thread while it waits.
func armDeadlineTick(onDeadline: in () -> Unit, stop: in BclCancellationTokenSource, deadlineNanos: in Long): Unit {
  val left = hostMillisUntilDeadline(deadlineNanos)
  if left <= 0 {
    onDeadline()
  } else {
    // `stop` can be disposed at any moment (`disposeSource`, `cancelDelay`), and reading
    // `stop.Token` then throws; this runs on a timer thread, where an escaping exception
    // ends the process, so a disposed `stop` ends the chain instead.
    try {
      val tick = BclCancellationTokenSource.new(left)
      val onTick: () -> Unit = { -> onDeadlineTick(onDeadline, stop, deadlineNanos, tick) }
      val _a = tokenRegister(tick.Token, onTick)
      val onStop: () -> Unit = { -> disposeQuietly(tick) }
      val _b = tokenRegister(stop.Token, onStop)
    } catch Exception {
      val _ = 0
    }
  }
}

func onDeadlineTick(
  onDeadline: in () -> Unit,
  stop: in BclCancellationTokenSource,
  deadlineNanos: in Long,
  tick: in BclCancellationTokenSource,
): Unit {
  disposeQuietly(tick)
  if not stop.IsCancellationRequested {
    armDeadlineTick(onDeadline, stop, deadlineNanos)
  }
}

/// Same as `makeCancelSource` but auto-cancels the resulting source once
/// `ms` milliseconds have elapsed on the monotonic clock: the token never
/// reads as cancelled before then, on every target.  A non-positive `ms`
/// is an already-elapsed deadline.  The deadline is armed before this
/// returns; `cancelSource` or `disposeSource` stops its timer.
@experimental
pub func makeCancelSourceTimeout(ms: in Int): CancellationTokenSource {
  val deadline = hostDeadlineAfterMs(ms)
  val inner = BclCancellationTokenSource.new()
  if ms <= 0 {
    inner.Cancel()
    return CancellationTokenSource(inner = inner, driverStop = None)
  }
  val stop = BclCancellationTokenSource.new()
  val cancelInner: () -> Unit = { -> cancelQuietly(inner) }
  armDeadlineTick(cancelInner, stop, deadline)
  return CancellationTokenSource(inner = inner, driverStop = Some(stop))
}

// =====================================================================
// Source operations.
// =====================================================================
/// Project a token from a source.  Multiple calls return the
/// same token (BCL semantics).
@experimental
pub func sourceToken(source: in CancellationTokenSource): CancellationToken {
  source.inner.Token
}

func stopDriver(source: in CancellationTokenSource): Unit {
  match source.driverStop {
    case Some(stop) -> {
      try {
        stop.Cancel()
      } catch Exception {
        // already disposed: the timer chain has ended.
        val _ = 0
      }
    }
    case None -> {
      val _ = 0
    }
  }
}

/// Request cancellation.  Idempotent: subsequent calls are no-ops.
/// Spawned async work observing the source's token will see
/// `isCancelled == true` (and any `delayWithCancel` / similar in
/// flight will throw `OperationCanceledException` at the next
/// resume point).
@experimental
pub func cancelSource(source: in CancellationTokenSource): Unit {
  stopDriver(source)
  source.inner.Cancel()
}

/// Release the source's unmanaged resources and stop its deadline timer.
/// Always safe to call after the source's last consumer has resumed.
@experimental
pub func disposeSource(source: in CancellationTokenSource): Unit {
  stopDriver(source)
  match source.driverStop {
    case Some(stop) -> {
      stop.Dispose()
    }
    case None -> {
      val _ = 0
    }
  }
  source.inner.Dispose()
}

// =====================================================================
// Token observation.
// =====================================================================
/// Has cancellation been requested for this token's source?
/// Async loops can poll this between iterations as a cheap
/// alternative to `throwIfCancelled`.
@experimental
pub func isCancelled(token: in CancellationToken): Bool {
  token.IsCancellationRequested
}

/// Throw `OperationCanceledException` (which Lyric catches as
/// `Exception`) when the token has been cancelled.  Use as a
/// cooperative cancellation point inside long-running synchronous
/// stretches that can't naturally suspend.
@experimental
pub func throwIfCancelled(token: in CancellationToken): Unit {
  token.ThrowIfCancellationRequested()
}

// =====================================================================
// Cancellable delay.
// =====================================================================
/// A timer that completes after `ms` milliseconds, never before: the BCL's
/// `Task.Delay(ms)` can complete a few milliseconds early (#9419), so this
/// completes a `TaskCompletionSource` from `armDeadlineTick` instead.  The
/// SM will suspend until `ms` elapses; a non-positive `ms` is already done.
@experimental
pub func delay(ms: in Int): Task {
  val tcs = TaskCompletionSource.new()
  val stop = BclCancellationTokenSource.new()
  val complete: () -> Unit = { -> completeDelay(tcs, stop) }
  armDeadlineTick(complete, stop, hostDeadlineAfterMs(ms))
  tcs.Task
}

func completeDelay(tcs: in TaskCompletionSource, stop: in BclCancellationTokenSource): Unit {
  val _ = tcs.TrySetResult()
  disposeQuietly(stop)
}

func cancelDelay(tcs: in TaskCompletionSource, stop: in BclCancellationTokenSource): Unit {
  val _ = tcs.TrySetCanceled()
  disposeQuietly(stop)
}

/// `delay(ms)` that ends early, cancelled, when `token` is cancelled:
/// the awaiting state machine resumes with `OperationCanceledException`
/// (caught as `Exception` on the Lyric side).  Phase C / D-progress-068.
@experimental
pub func delayWithCancel(ms: in Int, token: in CancellationToken): Task {
  val tcs = TaskCompletionSource.new()
  val stop = BclCancellationTokenSource.CreateLinkedTokenSource(token)
  val complete: () -> Unit = { -> completeDelay(tcs, stop) }
  val cancel: () -> Unit = { -> cancelDelay(tcs, stop) }
  val _r = tokenRegister(stop.Token, cancel)
  if not stop.IsCancellationRequested {
    armDeadlineTick(complete, stop, hostDeadlineAfterMs(ms))
  }
  tcs.Task
}

// =====================================================================
// BCL primitives used by structured-concurrency wrappers.
// =====================================================================
/// `Task.Run(action, token)` — schedule a `() -> Unit` closure
/// on the thread pool with scope-level cancellation.  Lyric's
/// `() -> Unit` closures lower to `System.Action`, so the BCL
/// `Task.Run(Action, CancellationToken)` overload is targeted.
/// stays @externTarget: delegate-typed parameters are only bridged
/// through @externTarget declarations (D122).  Explicitly `@externStatic`:
/// the delegate parameter can't be metadata-scored, so without a hint the
/// convention is only right by luck of the static default (F0027).
@externStatic
@externTarget("System.Threading.Tasks.Task.Run")
func taskRunWithCancel(action: in () -> Unit, token: in CancellationToken): Task = ()

/// `Task.WhenAll(tasks)` — returns a task that completes when
/// every element of `tasks` completes.  Throws the first failure
/// exception when any child faults.
/// stays @externTarget for now: an auto-FFI migration has not yet been
/// attempted post-#5329 (the runtime path through this binding, including
/// the empty-scope case, is now verified working on both targets — see the
/// module header's "D119 slice S3" bug (3) — but the migration itself is a
/// separate, unattempted follow-up, not a currently-known failure).
@externTarget("System.Threading.Tasks.Task.WhenAll")
func taskWhenAll(tasks: in slice[Task]): Task = ()

// =====================================================================
// Structured concurrency.  Group C / D-progress-stdlib-expand.
//
// `Scope` is now a native Lyric `protected type` rather than an
// extern alias for `Lyric.Stdlib.LyricTaskScope`.  It holds:
//   - `source`: a `CancellationTokenSource` for scope-level cancel
//   - `tasks`:  the list of registered child tasks
//
// Lock flavour: `PLRwLock` (has both `entry` and `func` members).
// Entry methods (addChild, cancel, dispose) acquire the write lock;
// func methods (token, snapshot) acquire the read lock.
//
// D119 slice S3 (sibling-cancel-on-first-fault) is NOT shipped here — see
// the module header for the three pre-existing MSIL-backend bugs found
// while investigating it.  `awaitAll` below still surfaces the first
// child's fault to the caller via `Task.WhenAll`; there is no eager
// cross-sibling cancel yet.
//
// The canonical usage pattern is unchanged:
//
//     async func parent(): Unit {
//       val scope = makeScope()
//       defer {
//         cancelScope(scope)
//         disposeScope(scope)
//       }
//       val tok = scopeToken(scope)
//       scopeSpawn(scope, child1(tok))
//       scopeSpawn(scope, child2(tok))
//       try {
//         await awaitAll(scope)
//       } catch Exception as e {
//         println("at least one child failed")
//       }
//     }
// =====================================================================
@experimental
pub protected type Scope {
  var source: CancellationTokenSource = makeCancelSource()
  var tasks: List[Task] = newList()
  // Drops the children that have finished before adding `t`, so a
  // long-lived scope that spawns without joining (a UI session running its
  // effects) holds only its running children.  The first child that did
  // not succeed is kept, so `awaitAll` still rethrows its failure.
  entry addChild(t: in Task): Unit {
    var keptFailure = false
    var i = 0
    while i < tasks.count {
      val c = tasks[i]
      if taskFinished(c) {
        if taskSucceeded(c) or keptFailure {
          tasks.removeAt(i)
        } else {
          keptFailure = true
          i = i + 1
        }
      } else {
        i = i + 1
      }
    }
    tasks.add(t)
  }
  func pendingCount(): Int {
    return tasks.count
  }
  func token(): CancellationToken {
    return sourceToken(source)
  }
  func snapshot(): slice[Task] {
    return tasks.toArray()
  }
  entry cancel(): Unit {
    cancelSource(source)
  }
  entry dispose(): Unit {
    disposeSource(source)
  }
}

/// Construct a fresh scope.  The scope owns a cancellation source
/// and an empty children list; spawn child tasks against it via
/// `scopeSpawn`, then `await awaitAll(scope)` to join them.  Always
/// pair construction with `defer { cancelScope(scope);
/// disposeScope(scope) }` so the source is released on scope exit.
@experimental
pub func makeScope(): Scope {
  return Scope()
}

/// Project the scope's cancellation token.  Pass to child tasks
/// so they observe scope-level cancellation requests.
@experimental
pub func scopeToken(s: in Scope): CancellationToken {
  return s.token()
}

/// Register an existing `Task` as a child of the scope.
@experimental
pub func scopeAdd(s: in Scope, child: in Task): Unit {
  s.addChild(child)
}

/// Spawn a zero-arg closure on the thread pool, scoped to `scope`.
/// The closure runs on a thread-pool thread with the scope's token;
/// it can poll `isCancelled(scopeToken(scope))` to honour cancel.
///
/// Named `scopeSpawn` rather than the more idiomatic `spawn`
/// because `spawn` is a soft keyword reserved for the future
/// `spawn expr` syntactic form (`ESpawn` in the parser AST).
@experimental
pub func scopeSpawn(s: in Scope, action: in () -> Unit): Unit {
  val tok = s.token()
  val t = taskRunWithCancel(action, tok)
  s.addChild(t)
}

/// The number of children the scope still tracks: those still running,
/// plus the first that failed.  A child that finished successfully is
/// dropped the next time the scope spawns.
@experimental
pub func scopePendingCount(s: in Scope): Int {
  return s.pendingCount()
}

func taskFinished(t: in Task): Bool {
  t.IsCompleted
}

func taskSucceeded(t: in Task): Bool {
  t.IsCompletedSuccessfully
}

/// Wait for every registered child to complete.  When any child
/// faults the call rethrows the underlying exception so the
/// caller's `try/catch` surfaces it.
@experimental
pub func awaitAll(s: in Scope): Task {
  return taskWhenAll(s.snapshot())
}

/// Explicitly cancel the scope's source.  Idempotent.  Useful
/// for defer-based cleanup that signals children to abort.
@experimental
pub func cancelScope(s: in Scope): Unit {
  s.cancel()
}

/// Release the scope's underlying source.  Always safe to call
/// from a `defer { ... }`.
@experimental
pub func disposeScope(s: in Scope): Unit {
  s.dispose()
}

// =====================================================================
// AsyncLocal-backed ambient cancellation (D-progress-071).
//
// Group D1 (D-progress-stdlib-expand, 2026-05):
//   The singleton `AsyncLocal<CancellationToken>` slot that backs
//   this API was previously held by the F# `AmbientSlot` class and
//   accessed via `@externTarget("Lyric.Stdlib.AmbientSlot.Slot")`.
//   It is now declared with `@asyncLocal val __ambientSlot` so the
//   emitter synthesises:
//     static readonly AsyncLocal<CancellationToken> __asynclocal___ambientSlot
//         = new AsyncLocal<CancellationToken>();
//   directly on this package's program type, with no F# involved.
//
// `currentToken()` reads an ambient slot that flows naturally
// across `await` boundaries via .NET's `AsyncLocal<T>`.
// `installToken(token)` writes to that slot and returns the
// previous value so the caller can restore on exit:
//
//     val previous = installToken(scopeToken(sc))
//     defer { restoreToken(previous) }
//
// Async children can then call `currentToken()` to inherit the
// scope's cancellation token without threading it through every
// signature.  `hasAmbient()` returns true when a non-default
// token is installed; useful for libraries that want to fall
// back to "no cancellation" when the caller didn't supply one.
// =====================================================================
@asyncLocal
val __ambientSlot: AsyncLocal[CancellationToken] = ()

@externInstance
@externTarget("System.Threading.AsyncLocal`1.Value")
func ambientValue(slot: in AsyncLocal[CancellationToken]): CancellationToken = ()

@externInstance
@externTarget("System.Threading.AsyncLocal`1.set_Value")
func setAmbientValue(slot: in AsyncLocal[CancellationToken], v: in CancellationToken): Unit = ()

// stays @externTarget for now: the only caller (`hasAmbient`, via
// `currentToken`) crashes on .NET on its first call in a process
// (#5330), so an auto-FFI migration cannot be runtime-verified until
// that is fixed.
@externInstance
@externTarget("System.Threading.CancellationToken.CanBeCanceled")
func tokenCanBeCanceled(token: in CancellationToken): Bool = ()

/// Read the ambient cancellation token.  Returns the
/// never-cancelled `CancellationToken.None` when no scope is
/// active.
@experimental
pub func currentToken(): CancellationToken {
  ambientValue(__ambientSlot)
}

/// Install `token` as the ambient.  Returns the previous value;
/// callers should `defer { restoreToken(previous) }` so the slot
/// is restored on scope exit (success or exception).
@experimental
pub func installToken(token: in CancellationToken): CancellationToken {
  val previous = currentToken()
  setAmbientValue(__ambientSlot, token)
  return previous
}

/// Restore the ambient slot to `previous`.  Idempotent when
/// `previous` is the same value already installed.
@experimental
pub func restoreToken(previous: in CancellationToken): Unit {
  setAmbientValue(__ambientSlot, previous)
}

/// True when the ambient slot holds a non-default token.  Used by
/// libraries to detect whether to honour the ambient or fall back
/// to no-cancellation semantics.
@experimental
pub func hasAmbient(): Bool {
  tokenCanBeCanceled(currentToken())
}

// =====================================================================
// Bounded-wait single-closure execution (#7461, D-progress-1021).
//
// `runWithin` runs an arbitrary `() -> T` closure off the calling
// thread and blocks the caller for at most `timeoutMs` — a real,
// preemptive bound: the caller genuinely stops waiting once the
// budget elapses even if the closure is still running.  Built
// entirely on the same `Task.Run(Action)` / `Task.Wait(int)`
// primitives `Health.Kernel.Net` (lyric-health) already used for its
// own (now-retired) private timeout kernel; see this file's own
// `taskRunWithCancel` for the delegate-bridging precedent.
//
// `T` never crosses the BCL boundary: the closure writes its result
// (or a panic message) into a captured `List` used as a one-slot cell,
// so the extern surface only ever deals with `() -> Unit` and stays
// untyped in `T`.
// =====================================================================
/// `Task.Wait(int)` — block the caller up to `timeoutMs` milliseconds;
/// returns `false` on timeout instead of throwing.
@axiom("System.Threading.Tasks.Task.Wait(int) — block the caller up to timeoutMs; returns false on timeout")
@externInstance
@externTarget("System.Threading.Tasks.Task.Wait")
func waitTaskMs(t: in Task, timeoutMs: in Int): Bool = ()

/// Run `action` off the calling thread and block for at most
/// `timeoutMs` milliseconds; returns `true` when `action` completed
/// within the budget, `false` on timeout. The non-generic engine
/// `runWithin[T]` builds on — kept `pub` (rather than the raw
/// `Task.Run`/`Task.Wait` primitives above) so a generic function's
/// per-caller specialisation only ever needs one exported name.
@experimental
pub func runActionWithin(action: in () -> Unit, timeoutMs: in Int): Bool
  requires: timeoutMs >= 0
{
  val deadline = hostDeadlineAfterMs(timeoutMs)
  val t = taskRunWithCancel(action, noCancellation())
  var done = waitTaskMs(t, timeoutMs)
  while not done {
    val left = hostMillisUntilDeadline(deadline)
    if left <= 0 {
      return false
    }
    done = waitTaskMs(t, left)
  }
  return true
}

/// Run `f` on a BCL thread-pool thread and block the calling thread
/// for at most `timeoutMs` milliseconds.
///
/// Returns `Some(result)` when `f` completes within the budget, or
/// `None` on timeout.  A timed-out computation keeps running in the
/// background: neither this API nor the BCL has a way to forcibly
/// abort it, so a slow `f` continues consuming a thread-pool thread
/// after `runWithin` has already returned `None` to its caller.
///
/// A panic inside `f` is captured on the background thread and, once
/// observed here (which only happens if it occurs before the
/// deadline), is **re-raised on the calling thread** — `runWithin`
/// itself panics with the same message, exactly as a direct call to
/// `f()` would.  Panics are never swallowed; a caller that wants
/// panic isolation on top of the timeout wraps the call in its own
/// `try { ... } catch Bug as b { ... }` (the pattern `Health`'s
/// `runCheckIsolated` uses).  A panic that occurs only after the
/// deadline has already elapsed is unobservable — the same
/// "keeps running in the background" caveat above.
@experimental
pub func runWithin[T](timeoutMs: in Int, f: in () -> T): Option[T]
  requires: timeoutMs >= 0
{
  val results: List[T] = newList()
  val panics: List[String] = newList()
  val action: () -> Unit = { -> try { results.add(f()) } catch Bug as b { panics.add(b.message) } }
  val completed = runActionWithin(action, timeoutMs)
  if not completed {
    return None
  }
  if panics.count > 0 {
    panic(panics[0])
  }
  if results.count > 0 {
    return Some(results[0])
  }
  return None
}
