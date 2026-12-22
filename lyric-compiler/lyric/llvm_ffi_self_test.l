//! llvm_ffi_self_test.l — end-to-end self-test for the N4 FFI surface of
//! `Lyric.LlvmCodegen`: `extern func` calls into libc/libm/lyric-rt,
//! String ↔ C-string bridging, `nativeAddrOf` / `nativeNullPtr`, and the
//! N4.5 callback trampolines (a Lyric closure passed to an extern func
//! parameter of function type, with the closure pointer riding the
//! callback's trailing `NativePtr[Byte]` userdata slot).
//!
//! The trampoline case runs a real second thread: pthread_create takes
//! the synthesised trampoline as its start routine and the closure as
//! `arg`; the closure (capturing a Lyric String by value) allocates a C
//! string on that thread and returns it through pthread_join's retval
//! out-parameter.  Compiled with `-fsanitize=address`, so a missed or
//! doubled release of the capture, or a leak of the returned buffer,
//! fails the run.
//!
//! Requires `clang` on PATH and a built runtime (`make -C lyric-rt`).
//! Run via native `lyric test` with LYRIC_LOAD_COMPILER=1:
//!   make -C lyric-rt && LYRIC_LOAD_COMPILER=1 lyric test lyric-compiler/lyric/llvm_ffi_self_test.l
@test_module
package Lyric.LlvmFfiSelfTest

import Std.Core
import Std.Collections
import Std.Testing
import Std.File as File
import Std.Path as Path
import Std.Process as Process
import Std.Environment as Environment
import Std.String as Str
import Std.Uuid as Uuid
import Lyric.Emitter
import Lyric.LlvmBridge

// ─────────────────────────────────────────────────────────────────────────────
// Harness (mirrors llvm_heap_self_test.l).
// ─────────────────────────────────────────────────────────────────────────────
record RunOutcome {
  exitCode: Int
  stdout: String
}

func compileAndRunWith(source: in String, sanitize: in Bool): RunOutcome {
  val stdlib = findStdlibSourcesNative()
  if stdlib.count == 0 {
    panic("native stdlib sources not found (run from the repo root or set LYRIC_STD_PATH)")
  }
  val dir = nativeScratchDir("lyric-llvm-ffi-selftest")
  val stem = Path.join(dir, "t_" + Uuid.uuidToString(Uuid.newUuid()))
  val flags: List[String] = newList()
  if sanitize {
    flags.add("-fsanitize=address")
  }
  if not compileToNativeWithFlags(source, stem, stdlib, "", "0", flags, newList(), "", true) {
    panic("native compilation failed for an FFI self-test program")
  }
  val noArgs: List[String] = newList()
  match Process.runCapture(stem, noArgs, 60000) {
    case Ok(res) -> RunOutcome(exitCode = nativeExitStatus(res.exitCode), stdout = res.stdout)
    case Err(e) -> panic("binary could not be started: " + e)
  }
}

func compileAndRun(source: in String): RunOutcome {
  compileAndRunWith(source, false)
}

func compileAndRunAsan(source: in String): RunOutcome {
  compileAndRunWith(source, true)
}

// ─────────────────────────────────────────────────────────────────────────────
// Tests.
// ─────────────────────────────────────────────────────────────────────────────
test "extern write sends bytes to stdout" {
  val src = "package T\n" + "extern func cWrite(fd: Int, buf: NativePtr[Byte], n: Long): Long = \"write\"\n" +
    "extern func toC(s: String): NativePtr[Byte] = \"lyric_string_to_cstring\"\n" +
    "extern func freeC(p: NativePtr[Byte]): Unit = \"lyric_cstring_free\"\n" +
    "@unsafe_ffi\n" +
    "func main(): Int {\n" +
    "  val p = toC(\"ffi\\n\")\n" +
    "  val n = cWrite(1, p, 4)\n" +
    "  freeC(p)\n" +
    "  if n == 4 {\n" +
    "    0\n" +
    "  } else {\n" +
    "    1\n" +
    "  }\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 0, "write: exit")
  assertEqual(r.stdout, "ffi\n", "write: stdout")
}

test "libm sin and sqrt externs" {
  val src = "package T\n" + "extern func cSqrt(x: Double): Double = \"sqrt\"\n" +
    "extern func cSin(x: Double): Double = \"sin\"\n" +
    "func main(): Int {\n" +
    "  val v = cSqrt(81.0) + cSin(0.0)\n" +
    "  v.toInt()\n" +
    "}\n"
  val r = compileAndRun(src)
  assertEqualInt(r.exitCode, 9, "libm: sqrt(81)+sin(0)")
}

test "cstring bridge strlen round-trip" {
  val src = "package T\n" + "extern func cStrlen(s: NativePtr[Byte]): Long = \"strlen\"\n" +
    "extern func toC(s: String): NativePtr[Byte] = \"lyric_string_to_cstring\"\n" +
    "extern func freeC(p: NativePtr[Byte]): Unit = \"lyric_cstring_free\"\n" +
    "@unsafe_ffi\n" +
    "func main(): Int {\n" +
    "  val p = toC(\"hello\")\n" +
    "  val n = cStrlen(p)\n" +
    "  freeC(p)\n" +
    "  n.toInt()\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 5, "strlen: exit is the length")
}

test "nativeNullPtr is a NULL argument" {
  // free(NULL) is defined as a no-op; under ASan a bad pointer would
  // abort instead.
  val src = "package T\n" + "extern func cFree(p: NativePtr[Byte]): Unit = \"free\"\n" + "@unsafe_ffi\n" +
    "func main(): Int {\n" +
    "  cFree(nativeNullPtr())\n" +
    "  0\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 0, "nativeNullPtr: free(NULL) no-op")
}

test "closure trampoline runs on a pthread" {
  // The full N4.5 loop: pthread_create's start routine is the
  // synthesised trampoline; `worker` rides along as the userdata (the
  // closure pointer in the NativePtr[Byte] argument position); the
  // closure captures a Lyric String by value, allocates a C string from
  // it ON THE SECOND THREAD, and returns it; main collects it through
  // pthread_join's retval out-param, measures it, and frees it.
  val src = "package T\n" +
    "extern func pthreadCreate(tid: NativePtr[Long], attr: NativePtr[Byte], start: (NativePtr[Byte]) -> NativePtr[Byte], arg: NativePtr[Byte]): Int = \"pthread_create\"\n" +
    "extern func pthreadJoin(tid: Long, retval: NativePtr[NativePtr[Byte]]): Int = \"pthread_join\"\n" +
    "extern func cStrlen(s: NativePtr[Byte]): Long = \"strlen\"\n" +
    "extern func toC(s: String): NativePtr[Byte] = \"lyric_string_to_cstring\"\n" +
    "extern func freeC(p: NativePtr[Byte]): Unit = \"lyric_cstring_free\"\n" +
    "@unsafe_ffi\n" +
    "func main(): Int {\n" +
    "  val msg = \"hello-from-thread\"\n" +
    "  val worker: () -> NativePtr[Byte] = { -> toC(msg) }\n" +
    "  var tid: Long = 0\n" +
    "  val rc = pthreadCreate(nativeAddrOf(tid), nativeNullPtr(), worker, worker)\n" +
    "  if rc != 0 {\n" +
    "    return 1\n" +
    "  }\n" +
    "  var outp: NativePtr[Byte] = nativeNullPtr()\n" +
    "  val rj = pthreadJoin(tid, nativeAddrOf(outp))\n" +
    "  if rj != 0 {\n" +
    "    return 2\n" +
    "  }\n" +
    "  val n = cStrlen(outp)\n" +
    "  freeC(outp)\n" +
    "  if n == 17 {\n" +
    "    0\n" +
    "  } else {\n" +
    "    3\n" +
    "  }\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 0, "trampoline: pthread round-trip")
}

test "trampolines dedup by callback signature" {
  // Two calls with distinct closures but the same callback C signature
  // share one trampoline; the emitted module must define it exactly
  // once (a duplicate define would fail clang).
  val src = "package T\n" +
    "extern func pthreadCreate(tid: NativePtr[Long], attr: NativePtr[Byte], start: (NativePtr[Byte]) -> NativePtr[Byte], arg: NativePtr[Byte]): Int = \"pthread_create\"\n" +
    "extern func pthreadJoin(tid: Long, retval: NativePtr[NativePtr[Byte]]): Int = \"pthread_join\"\n" +
    "extern func cStrlen(s: NativePtr[Byte]): Long = \"strlen\"\n" +
    "extern func toC(s: String): NativePtr[Byte] = \"lyric_string_to_cstring\"\n" +
    "extern func freeC(p: NativePtr[Byte]): Unit = \"lyric_cstring_free\"\n" +
    "@unsafe_ffi\n" +
    "func runOne(w: in () -> NativePtr[Byte]): Long {\n" +
    "  var tid: Long = 0\n" +
    "  val rc = pthreadCreate(nativeAddrOf(tid), nativeNullPtr(), w, w)\n" +
    "  if rc != 0 {\n" +
    "    return -1\n" +
    "  }\n" +
    "  var outp: NativePtr[Byte] = nativeNullPtr()\n" +
    "  val rj = pthreadJoin(tid, nativeAddrOf(outp))\n" +
    "  if rj != 0 {\n" +
    "    return -2\n" +
    "  }\n" +
    "  val n = cStrlen(outp)\n" +
    "  freeC(outp)\n" +
    "  n\n" +
    "}\n" +
    "@unsafe_ffi\n" +
    "func main(): Int {\n" +
    "  val a = \"aa\"\n" +
    "  val b = \"bbbb\"\n" +
    "  val wa: () -> NativePtr[Byte] = { -> toC(a) }\n" +
    "  val wb: () -> NativePtr[Byte] = { -> toC(b) }\n" +
    "  val na = runOne(wa)\n" +
    "  val nb = runOne(wb)\n" +
    "  val total = na + nb\n" +
    "  total.toInt()\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 6, "trampoline dedup: 2 + 4")
}

// ─────────────────────────────────────────────────────────────────────────────
// Guarded calls (D1509): `Std.HttpServerHost.runGuarded` recovers a panic of
// compiled code, but a panic inside a callback C invoked is not recoverable
// (the trampoline hides the recovery point), so it still ends the process.
// ─────────────────────────────────────────────────────────────────────────────
test "runGuarded recovers a panic of compiled code on native" {
  // Not an AddressSanitizer run: the abandoned frames' reference counts leak by design (D1509).
  val src = "package T\n" + "import Std.HttpServerHost\n" + "ref record Seen {\n" + "  var n: Int\n" + "}\n" +
    "func main(): Int {\n" +
    "  val seen = Seen(n = 0)\n" +
    "  runGuarded({ -> panic(\"guarded-boom\") }, { msg -> println(msg); seen.n = 1 })\n" +
    "  runGuarded({ -> panic(\"guarded-again\") }, { msg -> println(msg); seen.n = seen.n + 1 })\n" +
    "  println(\"after\")\n" +
    "  seen.n\n" +
    "}\n"
  val r = compileAndRun(src)
  assertEqualInt(r.exitCode, 2, "both panics were recovered")
  assertTrue(Str.contains(r.stdout, "guarded-boom"), "the first message arrived: " + r.stdout)
  assertTrue(Str.contains(r.stdout, "guarded-again"), "the second message arrived: " + r.stdout)
  assertTrue(Str.contains(r.stdout, "after"), "the program went on")
}

// ─────────────────────────────────────────────────────────────────────────────
// Lock and semaphore slots (`Std.HttpServerHost.Mutex`/`Semaphore`): the kernel
// malloc's a `lyric_mutex_*`/`lyric_sem_*` slot and the opaque type's
// `@nativeDtor` frees it with the last reference. Under AddressSanitizer a slot
// nobody freed fails LeakSanitizer, one freed under a task that still holds
// the lock fails as a use-after-free, and a slot freed twice as a double free.
// ─────────────────────────────────────────────────────────────────────────────
test "a Mutex and a Semaphore are freed with their last reference, and an early release is safe" {
  val src = "package T\n" + "import Std.HttpServerHost\n" + "ref record Holder {\n" + "  guard: Mutex\n" +
    "  wake: Semaphore\n" +
    "  var n: Int\n" +
    "}\n" +
    "func main(): Int {\n" +
    "  var total = 0\n" +
    "  var i = 0\n" +
    "  while i < 2000 {\n" +
    "    val h = Holder(guard = newMutex(), wake = newSem(0), n = 0)\n" +
    "    lock(h.guard)\n" +
    "    h.n = h.n + 1\n" +
    "    unlock(h.guard)\n" +
    "    semPost(h.wake)\n" +
    "    semWait(h.wake)\n" +
    "    if i % 2 == 0 {\n" +
    "      releaseSem(h.wake)\n" +
    "      releaseMutex(h.guard)\n" +
    "      releaseSem(h.wake)\n" +
    "    }\n" +
    "    total = total + h.n\n" +
    "    i = i + 1\n" +
    "  }\n" +
    "  println(toString(total))\n" +
    "  0\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 0, "no leak, double free or use-after-free: " + r.stdout)
  assertTrue(Str.contains(r.stdout, "2000"), "every iteration ran: " + r.stdout)
}

test "a task keeps the lock it captured alive after the frame that made it is gone" {
  val src = "package T\n" + "import Std.HttpServerHost\n" + "ref record Holder {\n" + "  guard: Mutex\n" +
    "  wake: Semaphore\n" +
    "  var n: Int\n" +
    "}\n" +
    "func main(): Int {\n" +
    "  val gate = newSem(0)\n" +
    "  val done = newSem(0)\n" +
    "  var i = 0\n" +
    "  while i < 200 {\n" +
    "    val h = Holder(guard = newMutex(), wake = newSem(0), n = 0)\n" +
    "    startTask({ -> semWait(gate); lock(h.guard); h.n = h.n + 1; unlock(h.guard); semPost(h.wake); semPost(done) })\n" +
    "    i = i + 1\n" +
    "  }\n" +
    "  var k = 0\n" +
    "  while k < 200 {\n" +
    "    semPost(gate)\n" +
    "    semWait(done)\n" +
    "    k = k + 1\n" +
    "  }\n" +
    "  println(\"tasks done\")\n" +
    "  0\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 0, "the locks outlived their creating frames: " + r.stdout)
  assertTrue(Str.contains(r.stdout, "tasks done"), "every task ran: " + r.stdout)
}

test "a panic in a callback that C invokes inside runGuarded still ends the process" {
  val src = "package T\n" + "import Std.HttpServerHost\n" +
    "extern func qsortR(base: NativePtr[Byte], n: Long, size: Long, cmp: (NativePtr[Byte], NativePtr[Byte], NativePtr[Byte]) -> Int, arg: NativePtr[Byte]): Unit = \"qsort_r\"\n" +
    "extern func rawAlloc(n: Long): NativePtr[Byte] = \"lyric_malloc_raw\"\n" +
    "@unsafe_ffi\n" +
    "func sortWithPanickingComparator(): Unit {\n" +
    "  val data = rawAlloc(16i64)\n" +
    "  val cmp: (NativePtr[Byte], NativePtr[Byte]) -> Int = { a, b -> panic(\"callback-boom\") }\n" +
    "  qsortR(data, 2i64, 8i64, cmp, cmp)\n" +
    "}\n" +
    "@unsafe_ffi\n" +
    "func main(): Int {\n" +
    "  runGuarded({ -> sortWithPanickingComparator() }, { msg -> println(\"recovered \" + msg) })\n" +
    "  println(\"survived\")\n" +
    "  0\n" +
    "}\n"
  val r = compileAndRun(src)
  assertTrue(r.exitCode != 0, "the process ended on the panic: exit " + toString(r.exitCode))
  assertFalse(Str.contains(r.stdout, "recovered"), "the callback panic was not recovered: " + r.stdout)
  assertFalse(Str.contains(r.stdout, "survived"), "the program did not go on: " + r.stdout)
}
