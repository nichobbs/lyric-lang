@cfg(feature = "native")
@io
package Web.Kernel.Runtime

import Std.Console
import Std.Core
import Std.Collections
import Std.HttpServerHost.{runGuarded}
import Web.Jobs

// ─── Crash isolation ─────────────────────────────────────────────────────────
// Native has no unwinding (D-N-003), so each call runs behind the recovery
// point of `Std.HttpServerHost.runGuarded` (D1509): a panic ends that call and
// reaches the same handling as the dotnet twin (`_kernel/net/web_prims.l`).
// Nothing on the abandoned frames runs, so their references leak and a `defer`
// there does not execute.
/// Run `job`; on a panic, report it and make a best-effort 500 response.
func runJobGuarded(job: in RequestJob): Unit {
  runGuarded(
    { -> job.run() },
    { message: String ->
      job.fail(message)
      // The recovery write can itself panic when the failure correlates with a
      // broken connection; keep it request-local.
      runGuarded(
        { -> job.recover() },
        { second: String -> Console.error("[lyric-web] failed to write the 500 response: " + second) }
      )
    }
  )
}

/// One worker tick; a failing tick is logged and the loop carries on.
func tickGuarded(worker: in Worker): Unit {
  runGuarded({ -> worker.tick() }, { message: String -> Console.error("[lyric-web] worker tick failed: " + message) })
}

/// One accept step. A failure of the listener itself is reported through the
/// loop's `fail`, which logs it, stops the listener and sets the exit code.
pub func runAcceptStep(loop: in AcceptLoop): Unit {
  runGuarded({ -> loop.step() }, { message: String -> loop.fail(message) })
}

// ─── Canonical paths ─────────────────────────────────────────────────────────
@axiom("lyric_path_real_ok (lyric-rt/src/lyric_fs.c, realpath(3); lyric_fs_win32.c, GetFinalPathNameByHandleW) sets *out only when it returns 0, and lyric_string_to_cstring / lyric_cstring_free conform to their documented contracts")
extern func rtPathRealOk(path: NativePtr[Byte], outp: NativePtr[String]): Int = "lyric_path_real_ok"

extern func toC(s: String): NativePtr[Byte] = "lyric_string_to_cstring"

extern func freeC(p: NativePtr[Byte]): Unit = "lyric_cstring_free"

/// How `realPath` ended.
pub union RealPathResult {
  /// The canonical absolute path, every link resolved.
  case Resolved(path: String)
  /// The path, or a link along it, names nothing.
  case Missing
  /// It could not be resolved for any other reason (a link loop, permissions).
  case Unresolvable
}

/// `path` with every symbolic link resolved and no `.`/`..` segments
/// (`realpath(3)`), for the static-file root check.
@unsafe_ffi
pub func realPath(path: in String): RealPathResult {
  var resolved: String = ""
  val c = toC(path)
  val rc = rtPathRealOk(c, nativeAddrOf(resolved))
  freeC(c)
  if rc == 0 {
    RealPathResult.Resolved(path = resolved)
  } else if rc == -1 {
    RealPathResult.Missing
  } else {
    RealPathResult.Unresolvable
  }
}
