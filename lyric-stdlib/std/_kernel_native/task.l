//! std/_kernel_native/task.l — native-target twin of `_kernel/task.l`:
//! cancellation tokens, structured-concurrency scopes, an ambient token and
//! bounded waits, over `pthread` threads from lyric-rt.
//!
//! The public surface is the `Std.Task` surface on the other two targets; the
//! native loader picks this file by basename.  The design follows the JVM twin
//! (`_kernel_jvm/task.l`), adapted to what native has:
//!
//!   - **No unwinding (D-N-003).**  A panic ends the process, so there is no
//!     fault to record or rethrow: a child that panics takes the program down
//!     with it, `awaitAll` never has a failure to report, and `runWithin` does
//!     not capture a panic from its closure.  `throwIfCancelled` panics, as it
//!     does on the other targets, but a panic cannot be caught here.
//!     `delayWithCancel` therefore returns early when its token is cancelled
//!     (callers test `isCancelled` afterwards) instead of panicking, since a
//!     routine cancellation must not end the process.
//!   - **Tasks are already resolved.**  `Task` is a record: `delay`,
//!     `delayWithCancel` and `awaitAll` block the calling thread and return a
//!     finished `Task`, and `scopeAdd` is a no-op.  `scopeSpawn` is the
//!     concurrency primitive: it starts the action on its own thread at once.
//!   - **No module state in a bundled stdlib package**, so every flag and child
//!     list is guarded by lyric-rt's one global lock (`lyric_global_lock`), and
//!     every wait blocks on lyric-rt's one global condition variable paired with
//!     it (`lyric_global_cond_*`).  A state change (a job finishing, a source
//!     cancelled) broadcasts the condition; each waiter re-tests its own
//!     predicate, and a timed wait gives up at its deadline.  Nothing polls.
//!   - **Deadlines are lazy.**  `makeCancelSourceTimeout` stores a monotonic
//!     deadline that `isCancelled` compares against; no timer thread exists.
//!     A wait that honours a token (`delayWithCancel`, `Std.Http`'s
//!     `*WithCancel*` sends) reads `deadlineNanos` and ends at that instant
//!     itself, on the same clock, so the token reads as cancelled by then.
//!   - **The ambient token is per thread** (a lyric-rt thread slot).  A child
//!     started by `scopeSpawn` inherits its parent's ambient token, as an
//!     `AsyncLocal` flows into `Task.Run` on .NET.
//!
//! Only `Std.Task` should import this.
@axiom("lyric_global_lock/unlock, lyric_global_cond_*, lyric_thread_ref_*, lyric_thread_spawn_detached, lyric_cancel_wake_signal and lyric_monotonic_nanos (lyric-rt) conform to their documented contracts; lyric_retain/lyric_release are the ARC primitives")
@runtime_checked
@io
package Std.Task

import Std.Core
import Std.Collections
import Std.TimeHost

extern func rtGlobalLock(): Unit = "lyric_global_lock"

extern func rtGlobalUnlock(): Unit = "lyric_global_unlock"

extern func rtGlobalCondWait(): Unit = "lyric_global_cond_wait"

extern func rtGlobalCondTimedWait(timeoutNanos: Long): Int = "lyric_global_cond_timedwait"

extern func rtGlobalCondBroadcast(): Unit = "lyric_global_cond_broadcast"

extern func rtThreadRefSet(obj: CancellationTokenSource): Unit = "lyric_thread_ref_set"

extern func rtThreadRefClear(): Unit = "lyric_thread_ref_clear"

extern func rtThreadRefGet(): CancellationTokenSource = "lyric_thread_ref_get"

extern func rtThreadRefHas(): Int = "lyric_thread_ref_has"

extern func rtMonotonicNanos(): Long = "lyric_monotonic_nanos"

extern func rtRetain(p: NativePtr[Byte]): Unit = "lyric_retain"

extern func rtRelease(p: NativePtr[Byte]): Unit = "lyric_release"

extern func rtCancelWakeSignal(source: CancellationTokenSource): Unit = "lyric_cancel_wake_signal"

extern func rtThreadSpawnDetached(start: (NativePtr[Byte]) -> NativePtr[Byte], arg: NativePtr[Byte]): Int = "lyric_thread_spawn_detached"

// =====================================================================
// Cancellation tokens.  A source owns the flag and an optional monotonic
// deadline (0 = none); a token is a view of its source (or of none).
// =====================================================================
// Every read and write of `cancelled` holds the global lock, so a source may
// be shared between tasks (D404).
@sendable
@experimental
pub ref record CancellationTokenSource {
  var cancelled: Bool = false
  deadlineNanos: Long
}

@experimental
pub record CancellationToken {
  source: Option[CancellationTokenSource]
}

/// A token that is never cancelled.
@experimental
pub func noCancellation(): CancellationToken {
  CancellationToken(source = None)
}

/// A fresh source.  Project its token with `sourceToken`; call `cancelSource`
/// to request cancellation.
@experimental
pub func makeCancelSource(): CancellationTokenSource {
  CancellationTokenSource(deadlineNanos = 0i64)
}

/// A source that cancels itself `ms` milliseconds from now.  The deadline is
/// checked by `isCancelled` against the monotonic clock, so a wall-clock step
/// cannot fire it early or late.
@experimental
pub func makeCancelSourceTimeout(ms: in Int): CancellationTokenSource {
  CancellationTokenSource(deadlineNanos = rtMonotonicNanos() + ms.toLong() * 1000000i64)
}

@experimental
pub func sourceToken(source: in CancellationTokenSource): CancellationToken {
  CancellationToken(source = Some(value = source))
}

/// Request cancellation.  Idempotent.  Wakes the waits that watch the source:
/// a `delayWithCancel`, and an I/O operation bounded by a wake pipe registered
/// for it (`Std.Http`'s `*WithCancel*` sends).
@experimental
pub func cancelSource(source: in CancellationTokenSource): Unit {
  rtGlobalLock()
  source.cancelled = true
  rtGlobalCondBroadcast()
  rtGlobalUnlock()
  rtCancelWakeSignal(source)
}

/// Nothing to release on this target; kept for API parity.
@experimental
pub func disposeSource(source: in CancellationTokenSource): Unit {
  ()
}

func sourceCancelled(src: in CancellationTokenSource): Bool {
  rtGlobalLock()
  val flagged = src.cancelled
  rtGlobalUnlock()
  if flagged {
    true
  } else if src.deadlineNanos > 0i64 {
    // A subtraction, so a clock that wraps still compares correctly.
    rtMonotonicNanos() - src.deadlineNanos >= 0i64
  } else {
    false
  }
}

/// Has cancellation been requested, explicitly or by an elapsed deadline?
@experimental
pub func isCancelled(token: in CancellationToken): Bool {
  match token.source {
    case Some(src) -> sourceCancelled(src)
    case None -> false
  }
}

/// Panics once the token is cancelled.  Native has no way to catch the panic.
@experimental
pub func throwIfCancelled(token: in CancellationToken): Unit {
  if isCancelled(token) {
    panic("OperationCanceledException: cancellation was requested")
  }
}

// =====================================================================
// Delay.  Both variants block the calling thread (module header).
// =====================================================================
/// A finished task: every `Task` this module returns has already resolved.
@experimental
pub record Task {
  done: Bool
}

/// Sleep for `ms` milliseconds.
@experimental
pub func delay(ms: in Int): Task {
  hostSleepMillis(ms)
  Task(done = true)
}

/// Sleep for `ms` milliseconds, returning as soon as `token` is cancelled
/// (callers check `isCancelled` afterwards).  The wait ends at the earlier of
/// the delay and the token's own deadline; `cancelSource` wakes it at once.
@experimental
pub func delayWithCancel(ms: in Int, token: in CancellationToken): Task {
  match token.source {
    case None -> hostSleepMillis(ms)
    case Some(src) -> {
      val endNanos = rtMonotonicNanos() + ms.toLong() * 1000000i64
      rtGlobalLock()
      var done = false
      while not done {
        val now = rtMonotonicNanos()
        var wait = endNanos - now
        if src.deadlineNanos > 0i64 {
          val toDeadline = src.deadlineNanos - now
          if toDeadline < wait {
            wait = toDeadline
          }
        }
        if wait <= 0i64 or src.cancelled {
          done = true
        } else {
          val _ = rtGlobalCondTimedWait(wait)
        }
      }
      rtGlobalUnlock()
    }
  }
  Task(done = true)
}

// =====================================================================
// Threads.
// =====================================================================
/// One started action; `finished` is read and written under the global lock.
@experimental
pub ref record Job {
  var finished: Bool = false
}

/// Run `work` on its own detached thread.  The closure is retained across the
/// spawn and released by the runtime when the thread ends.
@unsafe_ffi
func startThread(work: in () -> Unit): Unit {
  val worker: () -> NativePtr[Byte] = { -> work(); nativeNullPtr() }
  rtRetain(worker)
  val rc = rtThreadSpawnDetached(worker, worker)
  if rc != 0 {
    rtRelease(worker)
    panic("Std.Task: could not start a thread (errno " + rc.toString() + ")")
  }
}

func markFinished(job: in Job): Unit {
  rtGlobalLock()
  job.finished = true
  rtGlobalCondBroadcast()
  rtGlobalUnlock()
}

func waitFinished(job: in Job): Unit {
  rtGlobalLock()
  while not job.finished {
    rtGlobalCondWait()
  }
  rtGlobalUnlock()
}

// =====================================================================
// Structured concurrency.
// =====================================================================
@experimental
pub record Scope {
  source: CancellationTokenSource
  jobs: List[Job]
}

/// A fresh scope.  Start children with `scopeSpawn`, then `await awaitAll(s)`.
@experimental
pub func makeScope(): Scope {
  Scope(source = makeCancelSource(), jobs = newList())
}

/// The scope's cancellation token; children poll it to honour `cancelScope`.
@experimental
pub func scopeToken(s: in Scope): CancellationToken {
  sourceToken(s.source)
}

/// Registering an existing `Task` is a no-op: every `Task` here has already
/// finished.
@experimental
pub func scopeAdd(s: in Scope, child: in Task): Unit {
  ()
}

/// Start `action` on its own thread at once, scoped to `s`.  It does not run
/// at all if the scope was cancelled before the thread got going, and it
/// inherits the spawning thread's ambient token.
///
/// Named `scopeSpawn` because `spawn` is the keyword form.
@experimental
pub func scopeSpawn(s: in Scope, action: in () -> Unit): Unit {
  val job = Job()
  val inherited = currentToken()
  val source = s.source
  val work: () -> Unit = { ->
    if not sourceCancelled(source) {
      val previous = installToken(inherited)
      action()
      restoreToken(previous)
    }
    markFinished(job)
  }
  // Drop the children that have finished, so a long-lived scope that spawns
  // without joining holds only its running children.
  rtGlobalLock()
  var i = 0
  while i < s.jobs.count {
    if s.jobs[i].finished {
      s.jobs.removeAt(i)
    } else {
      i = i + 1
    }
  }
  s.jobs.add(job)
  rtGlobalUnlock()
  startThread(work)
}

/// The children the scope still tracks: those not yet dropped by a later spawn.
@experimental
pub func scopePendingCount(s: in Scope): Int {
  rtGlobalLock()
  val n = s.jobs.count
  rtGlobalUnlock()
  n
}

/// Block until every child started so far has finished.
@experimental
pub func awaitAll(s: in Scope): Task {
  val snapshot: List[Job] = newList()
  rtGlobalLock()
  for j in s.jobs {
    snapshot.add(j)
  }
  rtGlobalUnlock()
  for j in snapshot {
    waitFinished(j)
  }
  Task(done = true)
}

/// Request cancellation of the scope's token.  Idempotent.
@experimental
pub func cancelScope(s: in Scope): Unit {
  cancelSource(s.source)
}

@experimental
pub func disposeScope(s: in Scope): Unit {
  ()
}

// =====================================================================
// Ambient cancellation token (per thread).
// =====================================================================
/// The ambient token; `noCancellation()` when none is installed on this thread.
@experimental
pub func currentToken(): CancellationToken {
  if rtThreadRefHas() == 1 {
    CancellationToken(source = Some(value = rtThreadRefGet()))
  } else {
    noCancellation()
  }
}

func setAmbient(token: in CancellationToken): Unit {
  match token.source {
    case Some(src) -> rtThreadRefSet(src)
    case None -> rtThreadRefClear()
  }
}

/// Install `token` as the ambient on this thread; returns the previous value
/// to pass to `restoreToken`.
@experimental
pub func installToken(token: in CancellationToken): CancellationToken {
  val previous = currentToken()
  setAmbient(token)
  previous
}

@experimental
pub func restoreToken(previous: in CancellationToken): Unit {
  setAmbient(previous)
}

/// True when a cancellable token is installed on this thread.
@experimental
pub func hasAmbient(): Bool {
  rtThreadRefHas() == 1
}

// =====================================================================
// Bounded waits.
// =====================================================================
/// Run `action` on its own thread (with the caller's ambient token) and wait at
/// most `timeoutMs` milliseconds; true when it finished in time.  A timed-out
/// action keeps running.
@experimental
pub func runActionWithin(action: in () -> Unit, timeoutMs: in Int): Bool
  requires: timeoutMs >= 0
{
  val job = Job()
  val inherited = currentToken()
  startThread({ -> val previous = installToken(inherited); action(); restoreToken(previous); markFinished(job) })
  val deadline = rtMonotonicNanos() + timeoutMs.toLong() * 1000000i64
  rtGlobalLock()
  var left = deadline - rtMonotonicNanos()
  while not job.finished and left > 0i64 {
    val _ = rtGlobalCondTimedWait(left)
    left = deadline - rtMonotonicNanos()
  }
  val finished = job.finished
  rtGlobalUnlock()
  finished
}

/// Run `f` on its own thread and wait at most `timeoutMs` milliseconds:
/// `Some(result)` when it finished in time, `None` on timeout.  A timed-out
/// `f` keeps running.  A panic in `f` that finishes in time is raised again on
/// the caller, as the managed targets do, so a `catch` around the call sees it
/// (D1584); one in an `f` that timed out is dropped.
@experimental
pub func runWithin[T](timeoutMs: in Int, f: in () -> T): Option[T]
  requires: timeoutMs >= 0
{
  // The worker appends to `results` outside the global lock; the caller reads
  // it only after `markFinished` (which takes the lock) has run, so the append
  // happens before the read.
  val results: List[T] = newList()
  val failures: List[String] = newList()
  val action: () -> Unit = { -> try { results.add(f()) } catch Bug as b { failures.add(b.message) } }
  if not runActionWithin(action, timeoutMs) {
    return None
  }
  rtGlobalLock()
  val have = results.count > 0
  val failed = failures.count > 0
  rtGlobalUnlock()
  if failed {
    panic(failures[0])
  }
  if have {
    return Some(value = results[0])
  }
  None
}
