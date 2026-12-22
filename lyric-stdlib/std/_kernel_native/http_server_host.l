//! `Std.HttpServerHost` (native kernel): the per-target concurrency seam of the
//! shared HTTP server driver (docs/73 section 1.2, slice S2, D786). The
//! package, its public surface and its contracts are documented in the dotnet
//! twin, `_kernel/http_server_host.l`; this file implements them over the
//! lyric-rt primitives `_kernel_native/http_server.l` already uses:
//! `lyric_mutex_*` (reentrant), `lyric_sem_*`, `lyric_thread_create` /
//! `lyric_thread_join` and `lyric_thread_spawn_detached`.
//!
//! Native has no unwinding (D-N-003); `runGuarded` recovers a panic with a
//! `setjmp` recovery point in lyric-rt (`lyric_guarded_call`, D1509).
//!
//! **Closure lifetime (#6797).** A closure handed to a thread outlives the
//! spawning frame, whose scope-exit release would otherwise free it while the
//! new thread still reads its environment. Every spawn here retains the
//! closure first. `startTask` uses `lyric_thread_spawn_detached`, whose
//! thread releases that retain when its body returns; `workerAdd` is built on
//! `tryStartTask` and a completion count, so a finished task leaves nothing
//! behind whether or not anyone calls `workerJoinAll` (#9341). A failed spawn
//! releases the retain at once, since no thread will.
@axiom("lyric_mutex_*/lyric_sem_* (lyric-rt/src/lyric_posix.c), lyric_thread_create/lyric_thread_join/lyric_thread_spawn_detached (lyric-rt; pthread on POSIX hosts), lyric_retain/lyric_release (the ARC primitives) and malloc/free conform to their documented contracts")
@io
package Std.HttpServerHost

import Std.Core
import Std.Collections
import Std.TcpHost

extern func rtMallocRaw(n: Long): NativePtr[Byte] = "lyric_malloc_raw"

extern func rtMutexSize(): Int = "lyric_mutex_size"

extern func rtMutexInitRaw(m: NativePtr[Byte]): Unit = "lyric_mutex_init"

extern func rtMutexLockRaw(m: NativePtr[Byte]): Unit = "lyric_mutex_lock"

extern func rtMutexUnlockRaw(m: NativePtr[Byte]): Unit = "lyric_mutex_unlock"

extern func rtMutexFreeRaw(m: NativePtr[Byte]): Unit = "lyric_mutex_free"

extern func rtGateLockRaw(): Unit = "lyric_gate_lock"

extern func rtGateUnlockRaw(): Unit = "lyric_gate_unlock"

extern func rtSemSize(): Int = "lyric_sem_size"

extern func rtSemInitRaw(s: NativePtr[Byte], initial: Int): Unit = "lyric_sem_init"

extern func rtSemWaitRaw(s: NativePtr[Byte]): Unit = "lyric_sem_wait"

extern func rtSemTryWaitRaw(s: NativePtr[Byte]): Int = "lyric_sem_trywait"

extern func rtSemTimedWaitRaw(s: NativePtr[Byte], timeoutNs: Long): Int = "lyric_sem_timedwait"

extern func rtSemPostRaw(s: NativePtr[Byte]): Unit = "lyric_sem_post"

extern func rtSemFreeRaw(s: NativePtr[Byte]): Unit = "lyric_sem_free"

extern func pthreadCreate(tid: NativePtr[Long], start: (NativePtr[Byte]) -> NativePtr[Byte], arg: NativePtr[Byte]): Int = "lyric_thread_create"

extern func pthreadJoin(tid: Long, retval: NativePtr[NativePtr[Byte]]): Int = "lyric_thread_join"

extern func rtThreadSpawnDetached(start: (NativePtr[Byte]) -> NativePtr[Byte], arg: NativePtr[Byte]): Int = "lyric_thread_spawn_detached"

extern func rtGuardedCall(start: (NativePtr[Byte]) -> NativePtr[Byte], arg: NativePtr[Byte]): Int = "lyric_guarded_call"

extern func rtGuardedMessage(): String = "lyric_guarded_message"

extern func rtRetain(p: NativePtr[Byte]): Unit = "lyric_retain"

extern func rtRelease(p: NativePtr[Byte]): Unit = "lyric_release"

/// A no-op on native; the dotnet twin raises the thread pool minimum.
pub func ensureThreadCapacity(connections: in Int): Unit
  requires: connections >= 1
{
  ()
}

/// The cap on concurrently served connections when `LYRIC_HTTP_MAX_CONNECTIONS`
/// is unset: a connection is a pthread here, so 1000.
pub func defaultMaxConnections(): Int {
  1000
}

/// Run `work` on its own detached OS thread, fire-and-forget. The thread
/// releases the closure when `work` returns. `false` when the thread could not
/// be created (the retain is undone, nothing leaks).
@unsafe_ffi
pub func tryStartTask(work: in () -> Unit): Bool {
  val worker: () -> NativePtr[Byte] = { -> work(); nativeNullPtr() }
  rtRetain(worker)
  val rc = rtThreadSpawnDetached(worker, worker)
  if rc != 0 {
    rtRelease(worker)
    return false
  }
  true
}

/// Run `work` on its own detached OS thread, fire-and-forget. Panics if the
/// thread cannot be created; `tryStartTask` reports that as `false` instead.
@unsafe_ffi
pub func startTask(work: in () -> Unit): Unit {
  if not tryStartTask(work) {
    panic("Std.HttpServerHost.startTask: could not start a thread")
  }
}

/// What a server's accept loop does with one failed accept.
pub union AcceptOutcome {
  /// The listening socket is gone (the loop ends).
  case AcceptStop
  /// A failure of one connection (the loop goes on at once).
  case AcceptRetry
  /// Resource exhaustion, such as no file descriptors left (the loop goes on
  /// after a short pause).
  case AcceptBackoff
}

/// Classify a failed `hostAccept` by the portable `AcceptFailureKind` the
/// native transport attaches to it (issue #6805).
pub func acceptOutcome(e: in TcpError): AcceptOutcome {
  match e {
    case AcceptFailed(_, _, kind) -> match kind {
      case AcceptFatal -> AcceptStop
      case AcceptTransient -> AcceptRetry
      case AcceptOverloaded -> AcceptBackoff
    }
    case BindFailed(_) -> AcceptStop
    case _ -> AcceptRetry
  }
}

/// A process-wide lock that is never created or freed by anyone, for the one
/// decision a shared object cannot make about itself: whether it is still
/// there. `Std.HttpServer` holds it while it checks a listener's `released`
/// flag and registers a caller, and while it frees the listener's lock, so a
/// call that begins after a stop returned never locks a freed lock (#9349).
/// Not reentrant; hold it only for a short critical section that does not
/// block.
pub func lifetimeGateLock(): Unit {
  rtGateLockRaw()
}

pub func lifetimeGateUnlock(): Unit {
  rtGateUnlockRaw()
}

/// A reentrant mutual-exclusion lock over a malloc'd `lyric_mutex_*` slot. The
/// slot is destroyed and freed when the last reference to the `Mutex` drops
/// (`@nativeDtor`, D283), so a lock needs no explicit release and cannot be
/// freed under a thread that still holds a reference to it.
pub opaque type Mutex @nativeDtor("lyric_mutex_free") {
  var handle: NativePtr[Byte]
}

pub func newMutex(): Mutex {
  val h = rtMallocRaw(rtMutexSize().toLong())
  rtMutexInitRaw(h)
  Mutex(handle = h)
}

pub func lock(m: in Mutex): Unit {
  rtMutexLockRaw(m.handle)
}

pub func unlock(m: in Mutex): Unit {
  rtMutexUnlockRaw(m.handle)
}

/// Destroy and free the lock now instead of when its last reference drops.
/// Optional: a lock that is never released is freed with its last reference.
/// No thread may hold or wait on it, and it must not be used afterwards.
/// Idempotent.
pub func releaseMutex(m: in Mutex): Unit {
  val h = m.handle
  m.handle = nativeNullPtr()
  rtMutexFreeRaw(h)
}

/// A counting semaphore over a malloc'd `lyric_sem_*` slot, freed with its last
/// reference like `Mutex` (`@nativeDtor`, D283).
pub opaque type Semaphore @nativeDtor("lyric_sem_free") {
  var handle: NativePtr[Byte]
}

pub func newSem(initialCount: in Int): Semaphore {
  val h = rtMallocRaw(rtSemSize().toLong())
  rtSemInitRaw(h, initialCount)
  Semaphore(handle = h)
}

/// Block until a credit is available, then take it.
pub func semWait(s: in Semaphore): Unit {
  rtSemWaitRaw(s.handle)
}

/// Take a credit if one is available now; `false` and no wait otherwise.
pub func semTryWait(s: in Semaphore): Bool {
  rtSemTryWaitRaw(s.handle) == 1
}

/// Wait at most `timeoutMs` milliseconds for a credit: take one and return
/// `true`, or return `false` once the time has passed with none posted. A
/// `timeoutMs` of zero tries once, like `semTryWait`; a negative one is a
/// contract violation.
pub func semWaitFor(s: in Semaphore, timeoutMs: in Int): Bool
  requires: timeoutMs >= 0
{
  rtSemTimedWaitRaw(s.handle, timeoutMs.toLong() * 1000000i64) == 1
}

/// Add one credit and wake one waiter.
pub func semPost(s: in Semaphore): Unit {
  rtSemPostRaw(s.handle)
}

/// Destroy and free the semaphore now instead of when its last reference
/// drops. Optional, like `releaseMutex`. No thread may wait on it, and it must
/// not be used afterwards. Idempotent.
pub func releaseSem(s: in Semaphore): Unit {
  val h = s.handle
  s.handle = nativeNullPtr()
  rtSemFreeRaw(h)
}

/// Run `work` with a recovery point on this thread (`lyric_guarded_call`, D1509):
/// a panic raised by compiled code inside it ends `work` and is reported to
/// `onFailure` with its message and location, the thread then goes on. Native
/// has no unwinding, so nothing on the abandoned frames runs: reference counts
/// they owned leak and a `defer` there does not execute, but every Lyric lock
/// the thread took inside `work` is released. A panic in a task the scheduler
/// resumes, in a callback C invokes, or after more than 32 locks were taken
/// inside `work` is not recovered and ends the process, as with no guard.
@unsafe_ffi
pub func runGuarded(work: in () -> Unit, onFailure: in (String) -> Unit): Unit {
  val body: () -> NativePtr[Byte] = { -> work(); nativeNullPtr() }
  if rtGuardedCall(body, body) != 0 {
    onFailure(rtGuardedMessage())
  }
}

/// A set of tasks that can be waited for together. `pending` counts tasks
/// started and not yet finished; a finishing task posts to `idle` only for the
/// `workerJoinAll` callers (`joiners`) waiting at that moment, so a set that is
/// never joined holds no credits and no per-task state.
pub ref record WorkerSet {
  guard: Mutex
  idle: Semaphore
  var pending: Int
  var joiners: Int
}

pub func newWorkerSet(): WorkerSet {
  WorkerSet(guard = newMutex(), idle = newSem(0), pending = 0, joiners = 0)
}

// A task of `set` has ended: one fewer live task, and when none is left every
// `workerJoinAll` caller that is waiting is woken. Credits are posted only for
// registered joiners, so a set nobody joins accumulates nothing.
func workerFinished(set: in WorkerSet): Unit {
  lock(set.guard)
  set.pending = set.pending - 1
  var wake = 0
  if set.pending == 0 {
    wake = set.joiners
    set.joiners = 0
  }
  unlock(set.guard)
  var i = 0
  while i < wake {
    semPost(set.idle)
    i = i + 1
  }
}

/// Start `work` on its own detached OS thread as a member of `set`. `false`
/// when the thread could not be created (nothing was added, nothing leaks).
@unsafe_ffi
pub func workerAdd(set: in WorkerSet, work: in () -> Unit): Bool {
  lock(set.guard)
  set.pending = set.pending + 1
  unlock(set.guard)
  val started = tryStartTask({ -> defer { workerFinished(set) }; work() })
  if not started {
    workerFinished(set)
  }
  started
}

/// Block until every task added to `set` has finished, including tasks those
/// tasks add while this call waits. The set is empty afterwards.
pub func workerJoinAll(set: in WorkerSet): Unit {
  var waiting = true
  while waiting {
    lock(set.guard)
    if set.pending == 0 {
      unlock(set.guard)
      waiting = false
    } else {
      set.joiners = set.joiners + 1
      unlock(set.guard)
      semWait(set.idle)
    }
  }
}

/// Free the set's lock and semaphore. The set must be empty (joined) and not
/// used again.
pub func releaseWorkerSet(set: in WorkerSet): Unit {
  releaseSem(set.idle)
  releaseMutex(set.guard)
}
