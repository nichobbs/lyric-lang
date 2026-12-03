//! std/process.l - spawn child processes.
//!
//! Wraps the BCL Process API (declared in _kernel/process_host.l) with
//! a Result-returning surface.  All failures surface as IOError so callers
//! can handle spawn errors the same way as file-IO errors.
//!
//! Argument handling: arguments that contain spaces, double-quotes, or
//! backslashes are wrapped in double-quotes.  Backslashes are doubled first
//! so that trailing backslashes before the closing quote do not escape it
//! (Windows CRT CommandLineToArgvW convention; safe on all platforms).
@runtime_checked
@io
package Std.Process

import Std.Core
import Std.Collections
import Std.ProcessArgs
import Std.Errors
import Std.ProcessHost
import Std.ProcessCaptureHost
import Std.ProcessPipedHost

/// Build an argument string for inherited-stdio spawning.
///
/// Every argument is quoted in the Windows CRT `CommandLineToArgvW`
/// convention (`Std.ProcessArgs.argvJoin`; NOT POSIX shell quoting), so each
/// one — including an empty argument, or one containing blanks, tabs,
/// newlines, quotes or backslashes — reaches the child exactly as given. Exposed (not just used internally by
/// `run`/`runCapture`) so callers can render the same command line for
/// display purposes (e.g. a `--dry-run` preview of the command that would
/// be spawned); do not use the result for actual `sh`/`bash` execution.
@stable(since = "1.0")
pub func buildArgString(args: in List[String]): String {
  argvJoin(args)
}

/// Spawn a child process, inheriting the current process's stdio.
///
/// Returns `Ok(exitCode)` when the process exits normally.
/// Returns `Err(IoError)` if the executable cannot be started.
///
/// # Notes
/// - The child inherits stdin, stdout, and stderr.
/// - `executable` may be a bare name (resolved via `$PATH`) or a full path.
@stable(since = "1.0")
pub func run(executable: in String, args: in List[String]): Result[Int, IOError] {
  hostRunInheritedResult(executable, args)
}

/// Spawn a child process and return its exit code directly.
///
/// Panics with a `Bug` if the process cannot be started; use `run` for
/// recoverable error handling.
@stable(since = "1.0")
pub func runChecked(executable: in String, args: in List[String]): Int {
  match run(executable, args) {
    case Ok(code) -> code
    case Err(e) -> panic(IOError.message(e))
  }
}

// ── Captured-output subprocess API ────────────────────────────────────────────
/// Result of a piped-capture subprocess invocation.
///
/// `stdout` and `stderr` are the complete captured text.  `exitCode` is the
/// process exit code (-1 on spawn failure; -2 when killed after timeout).
/// `timedOut` is true when `timeoutMs` elapsed before the process exited.
@stable(since = "1.0")
pub record ProcessResult {
  stdout: String
  stderr: String
  exitCode: Int
  timedOut: Bool
}

// Project a raw `ProcessCaptureResult` kernel record into the public
// `ProcessResult` record.
func projectResult(raw: in ProcessCaptureResult): ProcessResult = ProcessResult(stdout = pcResultStdout(raw), stderr = pcResultStderr(raw), exitCode = pcResultExitCode(raw), timedOut = pcResultTimedOut(raw))

/// Spawn `executable` with `args`, capture its stdout and stderr, and return
/// a `ProcessResult` when the process exits (or is killed after `timeoutMs`).
/// `timeoutMs` must not be negative: every host kernel kills the child at
/// its first poll when it is zero, but they disagree on a negative value
/// (.NET reads it as "wait forever"), #7251 / #7379.
///
/// Stdout and stderr are drained in parallel to avoid pipe-buffer deadlock.
/// Returns `Err` if the executable cannot be started.
/// Native-backend coupling (D-N-023): calls to this function lowered
/// inside an `async func` body on `--target native` are redirected to
/// `Std.ProcessCaptureHost.hostRunCaptureListAsync` by arity-keyed
/// lookups in `lyric-compiler/lyric/llvm_codegen.l` (the intercept) and
/// `llvm_bridge.l` (the reachability walk).  Changing this signature's
/// arity silently disables that redirect — update both sites together.
@stable(since = "1.0")
pub func runCapture(executable: in String, args: in List[String], timeoutMs: in Int): Result[ProcessResult, String]
  requires: timeoutMs >= 0
{
  match hostRunCaptureList(executable, args, "", timeoutMs) {
    case Ok(raw) -> Ok(value = projectResult(raw))
    case Err(e) -> Err(error = e)
  }
}

/// Spawn `executable` with `args`, write `stdin` to the child's standard
/// input, capture stdout and stderr, and return a `ProcessResult`.
///
/// Returns `Err` if the executable cannot be started.
/// Native-backend coupling (D-N-023): like `runCapture` above, calls to
/// this function lowered inside an `async func` body on `--target native`
/// are redirected to `Std.ProcessCaptureHost.hostRunCaptureListAsync` by
/// arity-keyed lookups in `lyric-compiler/lyric/llvm_codegen.l` and
/// `llvm_bridge.l` — changing this signature's arity silently disables
/// that redirect; update both sites together.
@stable(since = "1.0")
pub func runCaptureWithInput(
  executable: in String, args: in List[String], stdin: in String, timeoutMs: in Int
): Result[ProcessResult, String]
  requires: timeoutMs >= 0
{
  match hostRunCaptureList(executable, args, stdin, timeoutMs) {
    case Ok(raw) -> Ok(value = projectResult(raw))
    case Err(e) -> Err(error = e)
  }
}

/// `runCapture` for an async caller (D1041): the same capture and result, awaited in place.  On `--target native`
/// a call of `runCapture` inside an `async func` is lowered as a call of this function, so the capture parks
/// only the calling task instead of blocking the scheduler thread (`nativeAsyncTwin` in llvm_codegen.l and
/// `coroAsyncTwin` in llvm_tir.l; the bridge keeps it reachable through `nativeAsyncTwinKey`).  Changing its
/// signature silently disables that redirect: update those sites together.
@experimental
pub async func runCaptureAsync(
  executable: in String, args: in List[String], timeoutMs: in Int
): Result[ProcessResult, String]
  requires: timeoutMs >= 0
{
  match hostRunCaptureListAsync(executable, args, "", timeoutMs) {
    case Ok(raw) -> Ok(value = projectResult(raw))
    case Err(e) -> Err(error = e)
  }
}

/// `runCaptureWithInput` for an async caller; see `runCaptureAsync`.
@experimental
pub async func runCaptureWithInputAsync(
  executable: in String,
  args: in List[String],
  stdin: in String,
  timeoutMs: in Int,
): Result[ProcessResult, String]
  requires: timeoutMs >= 0
{
  match hostRunCaptureListAsync(executable, args, stdin, timeoutMs) {
    case Ok(raw) -> Ok(value = projectResult(raw))
    case Err(e) -> Err(error = e)
  }
}

// ── Piped (long-lived bidirectional stdio) subprocess API ────────────────────
/// A running child process with piped stdin/stdout, for interactive or
/// streaming protocols (e.g. an MCP server's stdio transport) rather than a
/// single batch write-then-capture round trip. Stderr is inherited from
/// this process — see `_kernel/process_piped_host.l`'s module doc.
///
/// The child's stdout can be read a line at a time (`pipedReadLine`,
/// `pipedReadLineWithin`) or as raw bytes (`pipedReadBytes`,
/// `pipedReadBytesWithin`), and the two may be mixed freely on one process:
/// every read draws from a single buffer of the child's stdout bytes, so
/// nothing is lost or reordered. A line read returns the bytes up to the next
/// `\n` (a `\r` just before it is dropped) decoded as UTF-8 and leaves any
/// bytes after it buffered; the next byte read returns those buffered bytes
/// first, before reading more. A byte read never leaves bytes behind, so a
/// line read after it starts at the first byte not yet returned. Likewise
/// `pipedWriteLine` and `pipedWriteBytes` may be mixed: each write is flushed
/// before it returns.
@stable(since = "1.0")
pub record PipedProcess {
  handle: PipedHandle
}

/// Spawn `executable` with `args`, redirecting stdin and stdout for
/// bidirectional communication, line-oriented (e.g. NDJSON framing) or
/// byte-level (e.g. `Content-Length` framing).
///
/// Returns `Err(IOError)` if the executable cannot be started.
@stable(since = "1.0")
pub func spawnPiped(executable: in String, args: in List[String]): Result[PipedProcess, IOError] {
  match hostSpawnPipedResult(executable, args) {
    case Ok(h) -> Ok(value = PipedProcess(handle = h))
    case Err(e) -> Err(error = e)
  }
}

/// Read one line from the child's stdout, excluding the trailing newline.
/// `Ok(None)` marks clean EOF (typically because the child exited or closed
/// its stdout). At end of stream a final line with no newline is still
/// returned. See `PipedProcess` for mixing line and byte reads.
@stable(since = "1.0")
pub func pipedReadLine(p: in PipedProcess): Result[Option[String], String] {
  hostPipedReadLineResult(p.handle)
}

/// Outcome of `pipedReadLineWithin`: one line of the child's stdout
/// (excluding the trailing newline), clean end of stream (the child closed
/// its stdout or exited), or no complete line within the timeout.
@stable(since = "1.0")
pub union PipedReadOutcome {
  case PipedLine(line: String)
  case PipedEndOfStream
  case PipedTimedOut
}

/// Like `pipedReadLine`, but waits at most `timeoutMs` milliseconds for a
/// complete line; `0` returns only a line that is already available.
///
/// A read that times out loses nothing: bytes of an incomplete line stay
/// buffered, and a line that arrives after the deadline is returned, in
/// order, by the next `pipedReadLine` or `pipedReadLineWithin` (and the
/// buffered bytes are returned first by a `pipedReadBytes` or
/// `pipedReadBytesWithin`, if one comes next). The child is
/// not signalled; pair a timeout with `pipedKill` when the child should be
/// abandoned.
///
/// The blocking read behind a timed-out call is deliberately not cancelled:
/// cancelling it would drop the partial line the guarantee above preserves.
/// At most one such read is outstanding per handle, however many calls time
/// out, and the next read of either kind joins it. It ends when data arrives
/// or when `pipedKill` or `pipedClose` closes the stream, so a long-lived
/// process abandoning a silent child should `pipedKill` it.
@stable(since = "1.0")
pub func pipedReadLineWithin(p: in PipedProcess, timeoutMs: in Int): Result[PipedReadOutcome, String]
  requires: timeoutMs >= 0
{
  match hostPipedReadLineWithinResult(p.handle, timeoutMs) {
    case Err(e) -> Err(error = e)
    case Ok(outcome) -> match outcome {
      case HostPipedLine(line) -> Ok(value = PipedLine(line = line))
      case HostPipedEof -> Ok(value = PipedEndOfStream)
      case HostPipedTimedOut -> Ok(value = PipedTimedOut)
    }
  }
}

/// Write one line to the child's stdin. A trailing newline is appended and
/// the write is flushed immediately.
@stable(since = "1.0")
pub func pipedWriteLine(p: in PipedProcess, line: in String): Result[Unit, String] {
  hostPipedWriteLineResult(p.handle, line)
}

/// Outcome of `pipedReadBytesWithin`: bytes from the child's stdout (never
/// empty), clean end of stream (the child closed its stdout or exited), or no
/// bytes within the timeout.
@stable(since = "1.0")
pub union PipedBytesOutcome {
  case PipedBytes(bytes: slice[Byte])
  case PipedBytesEnd
  case PipedBytesTimedOut
}

/// Read raw bytes from the child's stdout, for protocols that frame their
/// own messages (e.g. a `Content-Length` body, which has no trailing
/// newline). Blocks until at least one byte is available, then returns the
/// bytes at hand (`Some`, never empty); `Ok(None)` marks clean end of stream.
///
/// Bytes a previous line read buffered past its line are returned first, in
/// one piece; see `PipedProcess` for mixing line and byte reads. No text
/// decoding is applied, so a multibyte UTF-8 character may be split across
/// two reads.
@stable(since = "1.0")
pub func pipedReadBytes(p: in PipedProcess): Result[Option[slice[Byte]], String] {
  match hostPipedReadBytesResult(p.handle) {
    case Err(e) -> Err(error = e)
    case Ok(read) -> match read {
      case HostPipedChunk(bytes) -> Ok(value = Some(value = bytes))
      case _ -> Ok(value = None)
    }
  }
}

/// Like `pipedReadBytes`, but waits at most `timeoutMs` milliseconds for
/// bytes; `0` returns only bytes that are already available.
///
/// A read that times out loses nothing, under the same rule as
/// `pipedReadLineWithin`: it consumes no bytes, and bytes that arrive after
/// the deadline are returned, in order, by the next read of either kind. At
/// most one blocking read is left outstanding per process, however many
/// calls time out; it ends when data arrives or when `pipedKill` or
/// `pipedClose` closes the stream.
@stable(since = "1.0")
pub func pipedReadBytesWithin(p: in PipedProcess, timeoutMs: in Int): Result[PipedBytesOutcome, String]
  requires: timeoutMs >= 0
{
  match hostPipedReadBytesWithinResult(p.handle, timeoutMs) {
    case Err(e) -> Err(error = e)
    case Ok(read) -> match read {
      case HostPipedChunk(bytes) -> Ok(value = PipedBytes(bytes = bytes))
      case HostPipedBytesEof -> Ok(value = PipedBytesEnd)
      case HostPipedBytesTimedOut -> Ok(value = PipedBytesTimedOut)
    }
  }
}

/// Write `bytes` to the child's stdin exactly as given: no newline is
/// appended and no text encoding is applied. The write is flushed before
/// this returns. Writing an empty slice only flushes.
@stable(since = "1.0")
pub func pipedWriteBytes(p: in PipedProcess, bytes: in slice[Byte]): Result[Unit, String] {
  hostPipedWriteBytesResult(p.handle, bytes)
}

/// True while the child process has not yet exited.
@stable(since = "1.0")
pub func pipedIsAlive(p: in PipedProcess): Bool {
  hostPipedIsAlive(p.handle)
}

/// Forcibly terminate the child process (and, where supported, its process
/// tree). Safe to call on an already-exited process.
@stable(since = "1.0")
pub func pipedKill(p: in PipedProcess): Unit {
  hostPipedKill(p.handle)
}

/// Close only the child's stdin (signals EOF without affecting its
/// stdout) — for a batch-style child that reads until EOF, then writes its
/// complete output and exits, while `pipedReadLine` keeps working
/// afterward. Use `pipedClose` to release everything once done.
@stable(since = "1.0")
pub func pipedCloseStdin(p: in PipedProcess): Unit {
  hostPipedCloseStdin(p.handle)
}

/// Block up to `timeoutMs` milliseconds for the child to exit. Returns
/// `true` if it exited within the deadline. `0` only checks whether it has
/// already exited; a negative timeout is a caller bug, since the host
/// kernels disagree on what it means (#7251).
@stable(since = "1.0")
pub func pipedWaitExit(p: in PipedProcess, timeoutMs: in Int): Bool
  requires: timeoutMs >= 0
{
  hostPipedWaitExit(p.handle, timeoutMs)
}

/// The child's OS exit code. Only meaningful once the child has exited
/// (`pipedIsAlive` is `false`, or `pipedWaitExit` returned `true`).
@stable(since = "1.0")
pub func pipedExitCode(p: in PipedProcess): Int {
  hostPipedExitCode(p.handle)
}

/// Close the child's stdin/stdout pipes and release the OS process handle.
/// Does not itself wait for or kill the child — call `pipedKill` first if
/// termination is required.
@stable(since = "1.0")
pub func pipedClose(p: in PipedProcess): Unit {
  hostPipedClose(p.handle)
}
