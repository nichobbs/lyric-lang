//! std/_kernel_jvm/process_capture_host.l — JVM host boundary for piped
//! process execution (stdout + stderr capture, exit code, timeout flag).
//!
//! Mirrors _kernel/process_capture_host.l for the JVM target.  Used by
//! the self-hosted verifier (`Lyric.Verifier`) to invoke z3/cvc5 and
//! by the source-generator runtime when running under `--target jvm`.
//!
//! Implementation: pure JVM auto-FFI against the JDK — no F# host shim and
//! no external Java helper JAR, consistent with the `_kernel_jvm/hash_host.l`
//! precedent (M-9) and the project's no-new-shim rule.
//!
//!   * `java.lang.ProcessBuilder(List<String>)` spawns the child.  The Lyric
//!     `List[T]` maps to `java.util.ArrayList` at runtime and scores as a
//!     reference-subtype match (score 1) against the `List` parameter.
//!   * `proc.getOutputStream/getInputStream/getErrorStream()` obtain the
//!     stdio pipes.  Instance methods are called on the object (`proc.start()`,
//!     `stream.available()`, `buf.write(chunk)`, etc.) via the instance auto-FFI
//!     path; only constructors and static methods use the `JType.method()`
//!     form.  Stdin is written in one shot (UTF-8 bytes) and closed.
//!   * Stdout and stderr are drained incrementally inside the `isAlive()` poll
//!     loop via `stream.available()`-bounded chunk reads into a
//!     `java.io.ByteArrayOutputStream`, preventing pipe-buffer deadlock.
//!     Each drain call costs two JNI crossings regardless of chunk size:
//!     one `readNBytes(avail)` and one `write(byte[])`.  (The previous
//!     byte-at-a-time loop cost 2×N JNI crossings for N available bytes.)
//!   * Wall-clock cap is enforced by comparing `System.currentTimeMillis()`
//!     against a computed deadline and calling `Process.destroyForcibly()`.
//!     (`Process.waitFor(long, TimeUnit)` is unavailable because the auto-FFI
//!     resolver skips enum types such as `java.util.concurrent.TimeUnit`.)
//!   * `Thread.sleep(1L)` (via `extern type JThread`) parks the polling thread
//!     for 1 ms per iteration, preventing 100% CPU spin while the child runs.
//!   * Output byte arrays are converted to Strings via
//!     `ByteArrayOutputStream.toString("UTF-8")`.
//!
//!   * `runCmd` applies the `Std.EnvironmentHost` setVar overlay (#7546) to
//!     the child's environment before `start()`, matching the .NET and
//!     native kernels where `setVar` mutates the real process environment
//!     block that a spawned child already inherits.
//!
//! Internal: only Std.ProcessCapture should import this.
@axiom("java.lang.ProcessBuilder + java.lang.Process + java.io stream contracts conform to documented JVM process/IO semantics")
@io
package Std.ProcessCaptureHost

import Std.Core
import Std.Collections
import Std.ProcessArgs
import Std.EnvironmentHost

// ── JDK extern types ──────────────────────────────────────────────────────────
extern type JProcessBuilder = "java.lang.ProcessBuilder"

// `ProcessBuilder.environment()`'s real return type — see
// `_kernel_jvm/process_host.l`'s identical declaration.
extern type JEnvMap[K, V] = "java.util.Map"

extern type JProcess = "java.lang.Process"

extern type JInputStream = "java.io.InputStream"

extern type JOutputStream = "java.io.OutputStream"

extern type JBAOS = "java.io.ByteArrayOutputStream"

extern type JThread = "java.lang.Thread"

// ── Wall-clock timer ─────────────────────────────────────────────────────────
@externTarget("java.lang.System.currentTimeMillis")
func currentTimeMillis(): Long = ()

// ── Result record ─────────────────────────────────────────────────────────────
/// Lyric record holding the captured output of a child process.
/// Structurally identical to the .NET kernel's `ProcessCaptureResult`
/// so `Std.ProcessCapture` compiles unchanged on both targets.
pub record ProcessCaptureResult {
  stdout: String
  stderr: String
  stdoutBytes: slice[Byte]
  stderrBytes: slice[Byte]
  exitCode: Int
  timedOut: Bool
}

pub func pcResultStdout(r: in ProcessCaptureResult): String {
  r.stdout
}

pub func pcResultStderr(r: in ProcessCaptureResult): String {
  r.stderr
}

// Raw captured bytes for stdout/stderr — the `ByteArrayOutputStream`
// accumulator's backing array, read via `toByteArray()` before the
// `toString("UTF-8")` decode.  No decode/re-encode round trip (#4753).
pub func pcResultStdoutBytes(r: in ProcessCaptureResult): slice[Byte] {
  r.stdoutBytes
}

pub func pcResultStderrBytes(r: in ProcessCaptureResult): slice[Byte] {
  r.stderrBytes
}

pub func pcResultExitCode(r: in ProcessCaptureResult): Int {
  r.exitCode
}

pub func pcResultTimedOut(r: in ProcessCaptureResult): Bool {
  r.timedOut
}

// ── Argument-string parser ────────────────────────────────────────────────────
// Split the `Std.ProcessArgs.argvJoin`-formatted `arguments` string back into
// an argv list (the decoder lives in Std.ProcessArgs, shared by every kernel,
// #7234), prefixed with `executable` so `ProcessBuilder` receives a complete
// command line.  `pub` so `Std.ProcessHost` shares it.
pub func parseArgString(executable: in String, argStr: in String): List[String] {
  val parsed: List[String] = newList()
  parsed.add(executable)
  val rest = argvSplit(argStr)
  var i = 0
  while i < rest.count {
    val a: String = rest[i]
    parsed.add(a)
    i = i + 1
  }
  parsed
}

// ── Incremental drain ─────────────────────────────────────────────────────────
// Drain however many bytes are currently available on `stream` into `buf`
// without blocking.  Called from the isAlive() poll loop so we never
// deadlock on a pipe whose buffer is full.
//
// Uses InputStream.readNBytes(int) (Java 11+): reads the entire available
// chunk in one JDK call and writes it to the accumulator in another, costing
// two JNI crossings per drain call regardless of how many bytes arrive.  The
// previous single-byte loop cost 2×N crossings for N bytes.
func drainAvailable(stream: in JInputStream, buf: in JBAOS): Unit {
  // `destroyForcibly()` closes the child's pipes, after which `available()`
  // throws `IOException: Stream closed` — both on later poll iterations and
  // on the final post-loop drain.  A dead stream has nothing left to drain;
  // swallow and keep whatever was captured before the kill (letting the
  // IOException escape turned every timeout kill into the spawn-failure
  // fallback: exitCode -1, timedOut false).
  try {
    val avail = stream.available()
    if avail > 0 {
      val chunk = stream.readNBytes(avail)
      buf.write(chunk)
    }
  } catch Bug as _ {
    ()
  }
}

// Tail-position forms: a discarded auto-FFI instance call on a parameter
// receiver emits no invoke on this backend (#5379).
func writeAllBytes(stream: in JOutputStream, bytes: in slice[Byte]): Unit {
  stream.write(bytes)
}

func closeOutput(stream: in JOutputStream): Unit {
  stream.close()
}

// ── Core implementation ───────────────────────────────────────────────────────
func runImpl(
  executable: in String, arguments: in String, stdinContent: in String, timeoutMs: in Int
): ProcessCaptureResult {
  runCmd(parseArgString(executable, arguments), stdinContent, timeoutMs)
}

// Copy the `Std.EnvironmentHost` setVar overlay onto `pb`'s environment map
// — see `_kernel_jvm/process_host.l`'s identical helper.
func applyEnvOverlay(pb: in JProcessBuilder): Unit {
  val env: JEnvMap[String, String] = pb.environment()
  hostForEachOverlayVar({ k, v -> val _: String? = env.put(k, v); () })
}

// Run the already-tokenised command line `cmdList` (executable first).
func runCmd(cmdList: in List[String], stdinContent: in String, timeoutMs: in Int): ProcessCaptureResult {
  val pb = JProcessBuilder.new(cmdList)
  applyEnvOverlay(pb)
  val proc = pb.start()

  // Feed stdin from its own virtual thread while this thread drains the
  // output pipes. Writing it all up front deadlocked (#7262): a child that
  // fills its stdout pipe before reading the rest of its input blocks on
  // write while this thread blocks on the stdin write, and the timeout
  // below is never reached. A write that fails because the child exited or
  // was killed ends the writer thread; nothing is left to deliver.
  val stdinStream = proc.getOutputStream()
  val stdinBytes = stringToUtf8Bytes(stdinContent)
  val stdinWriter = JThread.startVirtualThread(
    { ->
      try {
        writeAllBytes(stdinStream, stdinBytes)
      } catch Bug as _ {
        ()
      }
      try {
        closeOutput(stdinStream)
      } catch Bug as _ {
        ()
      };
      ()
    }
  )

  val stdoutStream = proc.getInputStream()
  val stderrStream = proc.getErrorStream()
  val stdoutBuf = JBAOS.new()
  val stderrBuf = JBAOS.new()

  val startMs = currentTimeMillis()
  val timeoutMsL = timeoutMs.toLong()
  var timedOut = false

  // Poll until the child exits, draining both pipes each iteration.
  // Sleep 1 ms per idle iteration to avoid spinning at 100% CPU.
  while proc.isAlive() {
    drainAvailable(stdoutStream, stdoutBuf)
    drainAvailable(stderrStream, stderrBuf)
    if not timedOut and currentTimeMillis() - startMs >= timeoutMsL {
      timedOut = true
      proc.destroyForcibly()
    }
    JThread.sleep(1i64)
  }

  // Final drain after the child exits (last bytes may arrive after isAlive → false).
  drainAvailable(stdoutStream, stdoutBuf)
  drainAvailable(stderrStream, stderrBuf)
  // The child has exited (or been killed), so its stdin pipe is closed and
  // the writer thread finishes promptly; the bound only guards a stalled
  // scheduler.
  stdinWriter.join(5000i64)

  val exitCode = if timedOut { -2 } else { try { proc.exitValue() } catch Bug as _ { -1 } }

  ProcessCaptureResult(
    stdout = stdoutBuf.toString("UTF-8"),
    stderr = stderrBuf.toString("UTF-8"),
    stdoutBytes = stdoutBuf.toByteArray(),
    stderrBytes = stderrBuf.toByteArray(),
    exitCode = exitCode,
    timedOut = timedOut
  )
}

// ── Public host functions ─────────────────────────────────────────────────────
/// Spawn `executable` with `arguments` (buildArgString format), write
/// `stdinContent` to its stdin, and return a `ProcessCaptureResult`.
/// Applies a 10-second wall-clock cap.  Returns exitCode = -1 on spawn failure.
pub func hostRunCapture(executable: in String, arguments: in String, stdinContent: in String): ProcessCaptureResult {
  try {
    runImpl(executable, arguments, stdinContent, 10000)
  } catch Bug as _ {
    ProcessCaptureResult(stdout = "", stderr = "", stdoutBytes = [], stderrBytes = [], exitCode = -1, timedOut = false)
  }
}

/// Variant with a caller-supplied `timeoutMs` wall-clock cap.
pub func hostRunCaptureTimeout(
  executable: in String, arguments: in String, stdinContent: in String, timeoutMs: in Int
): ProcessCaptureResult {
  try {
    runImpl(executable, arguments, stdinContent, timeoutMs)
  } catch Bug as _ {
    ProcessCaptureResult(stdout = "", stderr = "", stdoutBytes = [], stderrBytes = [], exitCode = -1, timedOut = false)
  }
}

// =====================================================================
// List-argv Result seam — the exception-free surface every kernel twin
// implements (issue #4752).  Absorbs the Bug into the error channel.
// =====================================================================
pub func hostRunCaptureList(
  executable: in String, args: in List[String], stdinContent: in String, timeoutMs: in Int
): Result[ProcessCaptureResult, String] {
  // The argv list goes to ProcessBuilder as-is: joining it into a quoted
  // string only for `parseArgString` to split it again is a lossy round trip
  // for no benefit.
  val cmdList: List[String] = newList()
  cmdList.add(executable)
  var i = 0
  while i < args.count {
    val arg: String = args[i]
    cmdList.add(arg)
    i += 1
  }
  try {
    Ok(value = runCmd(cmdList, stdinContent, timeoutMs))
  } catch Bug as b {
    Err(error = b.message)
  }
}

/// The coroutine-context twin of `hostRunCaptureList` (D1041): the same capture, as an async function so
/// `Std.Process.runCaptureAsync` has one definition on every target.  On this target the capture blocks the
/// calling thread; the native kernel's twin parks only the calling task.
pub async func hostRunCaptureListAsync(
  executable: in String,
  args: in List[String],
  stdinContent: in String,
  timeoutMs: in Int,
): Result[ProcessCaptureResult, String] {
  hostRunCaptureList(executable, args, stdinContent, timeoutMs)
}
