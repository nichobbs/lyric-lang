//! Std.HttpServerHost, the per-target concurrency seam of the shared HTTP
//! server driver (docs/73 slice S2, D786), on every target.
//!
//! Coverage: `startTask` runs its work on another thread; `Mutex` gives mutual
//! exclusion (a deliberately racy read-modify-write loses no update under the
//! lock) and is reentrant; `Semaphore` counts, `semTryWait` never blocks, a
//! `semWait` is woken by a later `semPost` from another thread and a post made
//! before the wait is not lost; `WorkerSet` joins every task, including tasks
//! added by tasks, and can be reused; `runGuarded` passes a clean run through
//! and reports a panic to `onFailure` on every target (on native through the
//! `setjmp` recovery point of `lyric_guarded_call`, D1509; the nesting, the
//! release of a lock the body held and recovery on many threads are checked
//! too, and a bare `lock` with no `defer` is released on native alone). The stress cases
//! hand closures to threads from a function that returns at once, the shape
//! behind the native closure-lifetime fix of #6797.
//!
//!   lyric test --target dotnet lyric-stdlib/tests/http_server_host_tests.l
//!   lyric test --target jvm lyric-stdlib/tests/http_server_host_tests.l
//!   lyric test --target native lyric-stdlib/tests/http_server_host_tests.l
@test_module
package Std.HttpServerHost.Tests

import Std.Core
import Std.Collections
import Std.HttpServerHost
import Std.String
import Std.TcpHost
import Std.Testing
import Std.Time as Time

ref record Counter {
  var n: Int
  var text: String
}

func newCounter(): Counter {
  Counter(n = 0, text = "")
}

// A read-modify-write with a yield-sized gap in the middle: without mutual
// exclusion concurrent increments overwrite each other.
func bumpUnderLock(m: in Mutex, c: in Counter, times: in Int): Unit {
  var i = 0
  while i < times {
    lock(m)
    val seen = c.n
    c.n = seen + 1
    unlock(m)
    i = i + 1
  }
}

// Starts `count` workers from a frame that is gone by the time they run, each
// closure capturing its own values.
func startWorkers(set: in WorkerSet, c: in Counter, m: in Mutex, count: in Int, perWorker: in Int): Int {
  var started = 0
  var i = 0
  while i < count {
    val step = perWorker
    if workerAdd(set, { -> bumpUnderLock(m, c, step) }) {
      started = started + 1
    }
    i = i + 1
  }
  started
}

func postAfter(s: in Semaphore, ms: in Int): Unit {
  startTask({ -> Time.sleepMillis(ms); semPost(s) })
}

func addOne(c: in Counter, m: in Mutex): Unit {
  lock(m)
  c.n = c.n + 1
  unlock(m)
}

func startMany(s: in Semaphore, count: in Int): Unit {
  var i = 0
  while i < count {
    val tag = i
    startTask({ -> if tag >= 0 { semPost(s) } })
    i = i + 1
  }
}

func spawnNested(set: in WorkerSet, c: in Counter, m: in Mutex): Unit {
  val _ = workerAdd(
    set,
    { -> Time.sleepMillis(30); val _ = workerAdd(set, { -> Time.sleepMillis(30); addOne(c, m) }); addOne(c, m) }
  );
  ()
}

func checkGuardCatches(): Unit {
  val c = newCounter()
  runGuarded({ -> panic("boom from work") }, { msg -> c.text = msg })
  assertTrue(c.text.contains("boom from work"), "runGuarded hands the panic message to onFailure")
  runGuarded({ -> c.n = 5 }, { msg -> c.n = 99 })
  assertEqualInt(c.n, 5, "a clean run does not call onFailure")
}

func lockedPanic(m: in Mutex, c: in Counter): Unit {
  lock(m)
  defer {
    unlock(m)
  }
  c.n = c.n + 1
  panic("panic with the lock held")
}

// A thread other than the guarded one takes `m` within two seconds.
func otherThreadCanLock(m: in Mutex): Bool {
  val done = newSem(0)
  val got = newCounter()
  startTask({ -> lock(m); got.n = 1; unlock(m); semPost(done) })
  val ok = semWaitFor(done, 2000)
  releaseSem(done)
  ok and got.n == 1
}

func checkGuardReleasesLock(): Unit {
  val m = newMutex()
  val c = newCounter()
  var i = 0
  while i < 3 {
    runGuarded({ -> lockedPanic(m, c) }, { msg -> c.text = msg })
    i = i + 1
  }
  assertEqualInt(c.n, 3, "each guarded call ran the body")
  assertTrue(c.text.contains("panic with the lock held"), "the message arrived")
  assertTrue(otherThreadCanLock(m), "the lock is free after the guarded panics")
  releaseMutex(m)
}

@cfg(target = "native")
func checkGuardReleasesBareLock(): Unit {
  val m = newMutex()
  val c = newCounter()
  runGuarded({ -> lock(m); lock(m); panic("bare lock") }, { msg -> c.text = msg })
  assertTrue(c.text.contains("bare lock"), "the message arrived")
  assertTrue(otherThreadCanLock(m), "every level of a lock taken without a defer is released")
  releaseMutex(m)
}

@cfg(not(target = "native"))
func checkGuardReleasesBareLock(): Unit {
}

func checkGuardNests(): Unit {
  val c = newCounter()
  runGuarded(
    { ->
      runGuarded({ -> panic("inner") }, { msg -> c.text = c.text + "[" + msg + "]" })
      c.n = c.n + 1
      panic("outer")
    },
    { msg -> c.text = c.text + "[" + msg + "]" }
  )
  assertEqualInt(c.n, 1, "the outer body went on after the inner panic was recovered")
  assertTrue(c.text.contains("[inner") and c.text.contains("[outer"), "both panics were reported, inner first")
}

func checkGuardOnOtherThreads(): Unit {
  val done = newSem(0)
  val c = newCounter()
  var i = 0
  while i < 8 {
    startTask({ -> runGuarded({ -> panic("worker panic") }, { msg -> bumpIfPanic(c, msg) }); semPost(done) })
    i = i + 1
  }
  var got = 0
  while got < 8 and semWaitFor(done, 5000) {
    got = got + 1
  }
  releaseSem(done)
  assertEqualInt(got, 8, "every task came back from its guarded panic")
}

func bumpIfPanic(c: in Counter, msg: in String): Unit {
  if msg.contains("worker panic") {
    c.n = c.n + 1
  }
}

@cfg(target = "dotnet")
func checkPanickingTaskStillJoins(): Unit {
  checkPanickingTaskStillJoinsBody()
}

@cfg(target = "jvm")
func checkPanickingTaskStillJoins(): Unit {
  checkPanickingTaskStillJoinsBody()
}

@cfg(target = "native")
func checkPanickingTaskStillJoins(): Unit {
}

func checkPanickingTaskStillJoinsBody(): Unit {
  val set = newWorkerSet()
  val _ = workerAdd(set, { -> panic("worker fails on purpose") })
  workerJoinAll(set)
  releaseWorkerSet(set)
  assertTrue(true, "workerJoinAll returned although a worker panicked")
}

// Tasks that park a thread (a server connection, a client's reader) must all
// start promptly once capacity is asked for. On a default dotnet pool the
// tasks past the core count start one per second or so, which left a gRPC
// client's reader task waiting for a server's and a connection's parked
// threads (#9514). This is the file's first test so the pool is still at its
// default when it runs; 150 is under the 200-thread floor of the smallest
// request and over any core count.
test "ensureThreadCapacity(1) lets 150 parked tasks all start promptly" {
  ensureThreadCapacity(1)
  val started = newSem(0)
  val release = newSem(0)
  val finished = newSem(0)
  val count = 150
  var i = 0
  while i < count {
    startTask({ -> semPost(started); semWait(release); semPost(finished) })
    i = i + 1
  }
  var seen = 0
  var waited = 0
  while seen < count and waited < 10000 {
    if semTryWait(started) {
      seen = seen + 1
    } else {
      Time.sleepMillis(5)
      waited = waited + 5
    }
  }
  i = 0
  while i < count {
    semPost(release)
    i = i + 1
  }
  // Every task must be out of its wait before the semaphores are freed: on
  // native `releaseSem` destroys the condition variable a task still waking
  // from `semWait` would use (a `pthread_cond_wait` panic on macOS, #9569).
  i = 0
  while i < count {
    semWait(finished)
    i = i + 1
  }
  assertEqualInt(seen, count, "every parked task started within 10 s")
  releaseSem(started)
  releaseSem(release)
  releaseSem(finished)
}

test "startTask runs its work on another thread" {
  val s = newSem(0)
  val c = newCounter()
  startTask({ -> c.n = 42; semPost(s) })
  semWait(s)
  assertEqualInt(c.n, 42, "the task ran and its write is visible after the semaphore")
  releaseSem(s)
}

test "many startTask closures handed over from a returned frame all run" {
  val s = newSem(0)
  startMany(s, 300)
  var i = 0
  while i < 300 {
    semWait(s)
    i = i + 1
  }
  assertFalse(semTryWait(s), "exactly one credit per task")
  releaseSem(s)
}

test "a mutex gives mutual exclusion across threads" {
  val m = newMutex()
  val c = newCounter()
  val set = newWorkerSet()
  val started = startWorkers(set, c, m, 8, 2000)
  assertEqualInt(started, 8, "every worker started")
  workerJoinAll(set)
  assertEqualInt(c.n, 16000, "no increment was lost")
  releaseWorkerSet(set)
  releaseMutex(m)
}

test "a mutex is reentrant" {
  val m = newMutex()
  val c = newCounter()
  lock(m)
  lock(m)
  c.n = 1
  unlock(m)
  unlock(m)
  val s = newSem(0)
  startTask({ -> lock(m); c.n = 2; unlock(m); semPost(s) })
  semWait(s)
  assertEqualInt(c.n, 2, "after both unlocks another thread can take the lock")
  releaseSem(s)
  releaseMutex(m)
}

test "a semaphore counts credits and semTryWait never blocks" {
  val s = newSem(2)
  assertTrue(semTryWait(s), "first initial credit")
  assertTrue(semTryWait(s), "second initial credit")
  assertFalse(semTryWait(s), "none left")
  semPost(s)
  semPost(s)
  semWait(s)
  assertTrue(semTryWait(s), "two posts gave two credits")
  assertFalse(semTryWait(s), "and no more")
  releaseSem(s)
}

test "a semaphore wait is woken by a later post from another thread" {
  val s = newSem(0)
  val started = Time.monotonicNanos()
  postAfter(s, 100)
  semWait(s)
  val elapsedMs = (Time.monotonicNanos() - started) / 1000000i64
  assertTrue(elapsedMs >= 80i64, "the wait blocked until the post")
  releaseSem(s)
}

test "semWaitFor takes a posted credit at once and times out against an empty semaphore" {
  val s = newSem(1)
  assertTrue(semWaitFor(s, 5000), "the initial credit is taken without waiting")
  val started = Time.monotonicNanos()
  assertFalse(semWaitFor(s, 60), "nothing was posted")
  val elapsedMs = (Time.monotonicNanos() - started) / 1000000i64
  assertTrue(elapsedMs >= 55i64, "it waited out the interval: " + elapsedMs.toString())
  assertTrue(elapsedMs < 2000i64, "and no longer: " + elapsedMs.toString())
  assertFalse(semWaitFor(s, 0), "a zero timeout tries once")
  semPost(s)
  assertTrue(semWaitFor(s, 0), "a zero timeout still takes a posted credit")
  releaseSem(s)
}

test "semWaitFor is woken by a post from another thread well before its timeout" {
  val s = newSem(0)
  val started = Time.monotonicNanos()
  postAfter(s, 80)
  assertTrue(semWaitFor(s, 10000), "the post arrived inside the timeout")
  val elapsedMs = (Time.monotonicNanos() - started) / 1000000i64
  assertTrue(elapsedMs >= 60i64, "it blocked until the post: " + elapsedMs.toString())
  assertTrue(elapsedMs < 5000i64, "and returned at the post, not at the timeout: " + elapsedMs.toString())
  releaseSem(s)
}

test "a post made before the wait is not lost" {
  val s = newSem(0)
  semPost(s)
  semWait(s)
  assertFalse(semTryWait(s), "the one credit was consumed")
  releaseSem(s)
}

test "workerJoinAll waits for slow tasks and tasks they add" {
  val set = newWorkerSet()
  val c = newCounter()
  val m = newMutex()
  spawnNested(set, c, m)
  workerJoinAll(set)
  assertEqualInt(c.n, 2, "the task and the task it added both finished before the join returned")
  releaseWorkerSet(set)
  releaseMutex(m)
}

test "workerJoinAll on an empty set returns and the set is reusable" {
  val set = newWorkerSet()
  workerJoinAll(set)
  val c = newCounter()
  val m = newMutex()
  var round = 0
  while round < 3 {
    val _ = workerAdd(set, { -> addOne(c, m) })
    workerJoinAll(set)
    round = round + 1
  }
  assertEqualInt(c.n, 3, "each round's task finished before its join returned")
  releaseWorkerSet(set)
  releaseMutex(m)
}

test "runGuarded runs the work and ensureThreadCapacity is harmless" {
  ensureThreadCapacity(1000)
  val c = newCounter()
  runGuarded({ -> c.n = 7 }, { msg -> c.n = 99 })
  assertEqualInt(c.n, 7, "the work ran")
}

test "runGuarded reports a panic to onFailure" {
  checkGuardCatches()
}

test "runGuarded releases a lock the panicking body held" {
  checkGuardReleasesLock()
}

test "runGuarded on native also releases a lock taken without a defer" {
  checkGuardReleasesBareLock()
}

test "runGuarded calls nest" {
  checkGuardNests()
}

test "runGuarded recovers on many threads at once" {
  checkGuardOnOtherThreads()
}

test "a worker that panicked still counts as joined" {
  checkPanickingTaskStillJoins()
}

test "tryStartTask runs its work and reports that the thread started" {
  val s = newSem(0)
  assertTrue(tryStartTask({ -> semPost(s) }), "the thread started")
  semWait(s)
  assertTrue(true, "the task ran")
  releaseSem(s)
}

test "defaultMaxConnections is a positive per-target cap" {
  assertTrue(defaultMaxConnections() >= 1000, "at least the one-thread-per-connection floor")
}

func outcomeCode(o: in AcceptOutcome): Int {
  match o {
    case AcceptStop -> 0
    case AcceptRetry -> 1
    case AcceptBackoff -> 2
  }
}

@cfg(target = "dotnet")
func failedAcceptCode(): Int {
  outcomeCode(acceptOutcome(AcceptFailed(message = "stopped")))
}

@cfg(target = "jvm")
func failedAcceptCode(): Int {
  outcomeCode(acceptOutcome(AcceptFailed(message = "stopped")))
}

@cfg(target = "native")
func failedAcceptCode(): Int {
  outcomeCode(acceptOutcome(AcceptFailed(message = "stopped", errno = 9, kind = AcceptFatal)))
}

test "acceptOutcome ends the loop on a dead listener and retries a failure of one connection" {
  assertEqualInt(failedAcceptCode(), 0, "a failed accept on a dead listener ends the loop")
  assertEqualInt(outcomeCode(acceptOutcome(BindFailed(message = "in use"))), 0, "a failed bind ends the loop")
  assertEqualInt(
    outcomeCode(acceptOutcome(TlsHandshakeFailed(message = "bad hello"))),
    1,
    "one bad connection is retried"
  )
  assertEqualInt(outcomeCode(acceptOutcome(TransportFailed(message = "reset"))), 1, "a transport failure is retried")
}

// #9341: a set whose tasks are never joined must not accumulate completion
// credits (the dotnet semaphore overflowed after 2^31 tasks) or per-task state
// (native kept a tid and a closure per task).
test "a set nobody joins holds no credit and no pending count once its tasks end" {
  val set = newWorkerSet()
  val c = newCounter()
  val m = newMutex()
  var i = 0
  while i < 200 {
    val _ = workerAdd(set, { -> addOne(c, m) })
    i = i + 1
  }
  var waited = 0
  while waited < 400 and set.pending > 0 {
    Time.sleepMillis(25)
    waited = waited + 1
  }
  assertEqualInt(set.pending, 0, "every finished task left the pending count")
  assertEqualInt(c.n, 200, "all 200 tasks ran")
  assertFalse(semTryWait(set.idle), "no completion credit was posted for a set nobody joined")
  workerJoinAll(set)
  releaseWorkerSet(set)
  releaseMutex(m)
}
