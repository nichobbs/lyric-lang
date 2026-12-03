//! std/_kernel/process_capture_host.l — trusted host boundary for piped
//! process execution (stdout + stderr capture, exit code, timeout flag).
//!
//! Used by the self-hosted verifier (`Lyric.Verifier`) to invoke z3/cvc5
//! and by the source-generator runtime (`Lyric.Generator`) to invoke
//! generator DLLs.  Implemented entirely in Lyric via direct BCL externs
//! (#1489: F# `Lyric.Emitter.ProcessCapture` shim eliminated).
//!
//! Internal: only Std.ProcessCapture and Std.Process should import this.
@axiom("System.Diagnostics.Process piped stdout/stderr capture")
@io
package Std.ProcessCaptureHost

import Std.Core
import Std.Collections
import Std.ProcessArgs
import Std.TimeHost

// ── BCL extern types ───────────────────────────────────────────────────────
extern type Psi = "System.Diagnostics.ProcessStartInfo"

extern type Proc = "System.Diagnostics.Process"

extern type ProcWriter = "System.IO.StreamWriter"

extern type ProcReader = "System.IO.StreamReader"

// Non-generic Task (base class) — returned by Stream.CopyToAsync(Stream).
// Using the non-generic base avoids the Task<T> invariant-generic TypeSpec
// issue that arose with the retired Task<string> / ReadToEndAsync approach.
extern type Task = "System.Threading.Tasks.Task"

// System.IO.Stream — the type of StreamReader.BaseStream, and the target
// type for CopyToAsync.
extern type Stream = "System.IO.Stream"

// MemoryStream used as an in-memory accumulator for each pipe drain.
extern type MemStream = "System.IO.MemoryStream"

// ── ProcessStartInfo setup ─────────────────────────────────────────────────
func newPsi(): Psi {
  Psi.new()
}

func psiFileName(psi: in Psi, v: in String): Unit {
  psi.FileName = v
}

func psiArguments(psi: in Psi, v: in String): Unit {
  psi.Arguments = v
}

func psiRedirectInput(psi: in Psi, v: in Bool): Unit {
  psi.RedirectStandardInput = v
}

func psiRedirectOutput(psi: in Psi, v: in Bool): Unit {
  psi.RedirectStandardOutput = v
}

func psiRedirectError(psi: in Psi, v: in Bool): Unit {
  psi.RedirectStandardError = v
}

func psiUseShell(psi: in Psi, v: in Bool): Unit {
  psi.UseShellExecute = v
}

func psiNoWindow(psi: in Psi, v: in Bool): Unit {
  psi.CreateNoWindow = v
}

// ── Process control ────────────────────────────────────────────────────────
// Process.Start(ProcessStartInfo) is a static method; the Psi parameter is
// not an instance receiver here — it is the sole argument.
func procStart(psi: in Psi): Proc {
  Proc.Start(psi)
}

func procStdinWriter(p: in Proc): ProcWriter {
  p.StandardInput
}

func procStdoutReader(p: in Proc): ProcReader {
  p.StandardOutput
}

func procStderrReader(p: in Proc): ProcReader {
  p.StandardError
}

// Returns true when the process exited within `ms` milliseconds, false on
// timeout.  .NET 5+ overload; we target .NET 10 so this is always available.
func procWaitMs(p: in Proc, ms: in Int): Bool {
  p.WaitForExit(ms)
}

func procKillTree(p: in Proc, entireProcessTree: in Bool): Unit {
  p.Kill(entireProcessTree)
}

func procExitCode(p: in Proc): Int {
  p.ExitCode
}

// Monotonic milliseconds, for spending one timeout budget across the stdin
// write and the wait for exit.
@externTarget("System.Environment.get_TickCount64")
func tickCountMs(): Long = ()

// ── Stdin write ────────────────────────────────────────────────────────────
func writerClose(w: in ProcWriter): Unit {
  w.Close()
}

// Start writing `s` without blocking the caller; the returned Task completes
// once the child has taken all of it (or faults if the pipe breaks).
func writerWriteAsync(w: in ProcWriter, s: in String): Task {
  w.WriteAsync(s)
}

// ── Async pipe drain (MemoryStream-based) ─────────────────────────────────
// Instead of ReadToEndAsync() → Task<string> (which hits invariant-generic
// cast issues with the current TypeSpec builder), we drain each pipe's
// underlying Stream into a MemoryStream via CopyToAsync() → Task (non-
// generic base class).  Both drains start concurrently before WaitForExit,
// preventing the pipe-buffer-full deadlock (#3029).
// The underlying raw Stream from a StreamReader — the drain target for
// CopyToAsync so we bypass the generic Task<string> problem.
func readerBaseStream(r: in ProcReader): Stream {
  r.BaseStream
}

// Create a fresh MemoryStream accumulator.
func newMemStream(): MemStream {
  MemStream.new()
}

// Drain `src` into `dst` asynchronously and return a non-generic Task.
// `dst` is declared as MemStream (not Stream) because the self-hosted
// type-checker doesn't recognize MemStream as a subtype of Stream, so a
// call site passing a MemStream value needs the parameter typed as
// MemStream to type-check.  The instance-call auto-FFI overload scorer does
// walk base types, so `src.CopyToAsync(dst)` binds the real
// `Stream.CopyToAsync(Stream)` MemberRef from metadata even though `dst` is
// the derived `MemoryStream`.
func streamCopyTo(src: in Stream, dst: in MemStream): Task {
  src.CopyToAsync(dst)
}

// Block for up to `ms` milliseconds until the drain Task completes.
// Returns true on completion, false on timeout.
func drainWaitMs(t: in Task, ms: in Int): Bool {
  if ms < 0 {
    return t.Wait(ms)
  }
  // The BCL wait counts a millisecond tick clock and can return up to a few
  // ms before `ms` have elapsed (#9419); wait again for what is left.
  val deadline = hostDeadlineAfterMs(ms)
  var done = t.Wait(ms)
  while not done {
    val left = hostMillisUntilDeadline(deadline)
    if left <= 0 {
      return false
    }
    done = t.Wait(left)
  }
  return true
}

// Seek the MemStream back to the start so the StreamReader sees the full
// content.  Position is Int64 (Long); pass 0i64.
func memStreamResetPos(ms: in MemStream, pos: in Long): Unit {
  ms.Position = pos
}

// Wrap a MemStream in a new StreamReader for decoding.  Reuses the ProcReader
// extern type (same CLR type).  Stays @externTarget: unlike the instance-call
// scorer (see streamCopyTo), the metadata `.ctor` auto-FFI resolver does not
// match a constructor whose argument is an extern-type value — a `MemStream`
// argument never binds the `StreamReader(Stream)` ctor at a `.new()` call
// site.
@externTarget("System.IO.StreamReader..ctor")
func newProcReaderFrom(s: in MemStream): ProcReader = ()

// Synchronously read all remaining content from a StreamReader.  Safe here
// because all content is already buffered in the MemStream.
func readAllSync(r: in ProcReader): String {
  r.ReadToEnd()
}

// Snapshot the MemStream's full backing buffer as a genuine byte[] (mapped
// to `slice[Byte]`) — independent of the StreamReader's read position, so
// it can be captured alongside (rather than instead of) the decoded String
// without disturbing `readAllSync` (#4753).  `ToArray()` always copies the
// whole buffer regardless of `Position`.
func memStreamToArray(ms: in MemStream): slice[Byte] {
  ms.ToArray()
}

// ── Public result record ───────────────────────────────────────────────────
// Replaces the former opaque `extern type ProcessCaptureResult =
// "Lyric.Emitter.ProcessCapture+CaptureResult"`.
pub record ProcessCaptureResult {
  stdout: String
  stderr: String
  stdoutBytes: slice[Byte]
  stderrBytes: slice[Byte]
  exitCode: Int
  timedOut: Bool
}

// Field accessors — preserved for backward compatibility with Std.ProcessCapture
// and Std.Process which reference these names directly.
pub func pcResultStdout(r: in ProcessCaptureResult): String {
  r.stdout
}

pub func pcResultStderr(r: in ProcessCaptureResult): String {
  r.stderr
}

// Raw captured bytes for stdout/stderr, sourced directly from the drain
// MemoryStream before the StreamReader UTF-8 decode — no decode/re-encode
// round trip (#4753).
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

// ── Core subprocess implementation ────────────────────────────────────────
func runImpl(exe: in String, args: in String, stdinContent: in String, timeoutMs: in Int): ProcessCaptureResult {
  val psi = newPsi()
  psiFileName(psi, exe)
  psiArguments(psi, args)
  psiRedirectInput(psi, true)
  psiRedirectOutput(psi, true)
  psiRedirectError(psi, true)
  psiUseShell(psi, false)
  psiNoWindow(psi, true)

  val startMs = tickCountMs()
  val proc = procStart(psi)

  // Launch concurrent async drains BEFORE anything can block: a child that
  // writes more than a pipe buffer (~64 KB) to stdout or stderr blocks until
  // someone reads it.
  val stdoutBuf = newMemStream()
  val stderrBuf = newMemStream()
  val stdoutTask = streamCopyTo(readerBaseStream(procStdoutReader(proc)), stdoutBuf)
  val stderrTask = streamCopyTo(readerBaseStream(procStderrReader(proc)), stderrBuf)

  // Only then feed stdin, asynchronously and within the same timeout budget.
  // Writing it synchronously before the drains started deadlocked (#7262):
  // a child that fills its stdout pipe before reading the rest of its input
  // blocks on write while this thread blocks on the stdin write, and the
  // timeout below is never reached. A child that never reads its input at
  // all now simply times out. A write that faults because the child already
  // exited leaves nothing to deliver.
  val w = procStdinWriter(proc)
  val stdinDelivered = try {
    drainWaitMs(writerWriteAsync(w, stdinContent), timeoutMs)
  } catch Bug as _ {
    true
  }
  if stdinDelivered {
    try {
      writerClose(w)
    } catch Bug as _ {
      ()
    }
  }

  // Wait for the child to finish with whatever is left of the timeout.
  val elapsedMs = (tickCountMs() - startMs).toInt()
  val remainingMs = if elapsedMs >= timeoutMs { 0 } else { timeoutMs - elapsedMs }
  val exited = stdinDelivered and procWaitMs(proc, remainingMs)
  val timedOut = not exited
  if timedOut {
    try {
      procKillTree(proc, true)
    } catch Bug as _ {
      ()
    }
  }

  // Collect drain results with a 5-second fallback timeout per task so
  // a slow kernel reap or a race between kill and child writes cannot block
  // the calling thread indefinitely (#3029).  After the task completes,
  // reset the MemStream position and wrap in a StreamReader to decode.
  //
  // This timeout applies on BOTH the timed-out-process path and the
  // normal-exit path (#4046): a process that exits normally closes its
  // stdout/stderr pipe write-ends, so the drain tasks (already running
  // since before WaitForExit, see above) have nothing left to wait on and
  // finish reading whatever was already buffered almost immediately --
  // the 5s cap is a safety net against a slow kernel reap or scheduling
  // stall, not an expected wait on the normal-exit path. If a real
  // regression is ever observed where legitimate output gets truncated on
  // normal exit, that's a sign the drain task genuinely didn't keep up
  // with the child's output rate, which would warrant revisiting this
  // rather than silently extending the cap.
  val drainTimeoutMs = 5000
  val stdoutWaited = try {
    drainWaitMs(stdoutTask, drainTimeoutMs)
  } catch Bug as _ {
    false
  }
  val stderrWaited = try {
    drainWaitMs(stderrTask, drainTimeoutMs)
  } catch Bug as _ {
    false
  }

  // Snapshot the raw bytes first (position-independent), then decode the
  // String from the same completed drain — both reads see the identical
  // buffered content, so `stdoutBytes` is never a re-encode of `stdout`;
  // it is the source `stdout` was decoded from (#4753).
  val stdoutBytes: slice[Byte] = if stdoutWaited {
    try {
      memStreamToArray(stdoutBuf)
    } catch Bug as _ {
      []
    }
  } else {
    []
  }
  val stdout = if stdoutWaited {
    try {
      memStreamResetPos(stdoutBuf, 0i64)
      readAllSync(newProcReaderFrom(stdoutBuf))
    } catch Bug as _ {
      ""
    }
  } else {
    ""
  }
  val stderrBytes: slice[Byte] = if stderrWaited {
    try {
      memStreamToArray(stderrBuf)
    } catch Bug as _ {
      []
    }
  } else {
    []
  }
  val stderr = if stderrWaited {
    try {
      memStreamResetPos(stderrBuf, 0i64)
      readAllSync(newProcReaderFrom(stderrBuf))
    } catch Bug as _ {
      ""
    }
  } else {
    ""
  }
  val code = try {
    procExitCode(proc)
  } catch Bug as _ {
    if timedOut {
      -2
    } else {
      -1
    }
  }

  ProcessCaptureResult(
    stdout = stdout,
    stderr = stderr,
    stdoutBytes = stdoutBytes,
    stderrBytes = stderrBytes,
    exitCode = code,
    timedOut = timedOut
  )
}

// ── Public entry points ────────────────────────────────────────────────────
// Spawn `executable` with a pre-formed `arguments` string, write
// `stdinContent` to the child's stdin, close stdin, and return a
// `ProcessCaptureResult`.  Spawn failures and I/O errors are silently
// absorbed (backward-compatible behaviour for `Std.ProcessCapture` callers).
pub func hostRunCapture(executable: in String, arguments: in String, stdinContent: in String): ProcessCaptureResult {
  try {
    runImpl(executable, arguments, stdinContent, 10000)
  } catch Bug as _ {
    ProcessCaptureResult(stdout = "", stderr = "", stdoutBytes = [], stderrBytes = [], exitCode = -1, timedOut = false)
  }
}

// Variant of `hostRunCapture` with a caller-supplied `timeoutMs` wall-clock
// cap.  Spawn failures and I/O errors are silently absorbed, matching
// `hostRunCapture`'s behaviour (#6261; previously propagated as exceptions,
// which crashed callers instead of surfacing a failed `ProcessCaptureResult`).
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
// List-argv Result seam — the exception-free surface both kernel twins
// implement (issue #4752).  The argv rides as a List[String] because
// the native runner execs argv directly (never a shell string); this
// managed side joins to the quoted argument string runImpl expects and
// absorbs the Bug into the error channel.
// =====================================================================
pub func hostRunCaptureList(
  executable: in String, args: in List[String], stdinContent: in String, timeoutMs: in Int
): Result[ProcessCaptureResult, String] {
  try {
    Ok(value = runImpl(executable, argvJoin(args), stdinContent, timeoutMs))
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
