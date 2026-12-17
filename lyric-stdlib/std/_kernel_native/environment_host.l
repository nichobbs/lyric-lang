//! std/_kernel_native/environment_host.l — native-target process-state
//! boundary.
//!
//! The `--target native` twin of `_kernel/environment_host.l`, selected
//! by the native source loader by basename.  Implements the
//! exception-free Option seam (issue #4752) that `Std.Environment`
//! delegates to, over the audited lyric-rt helpers (`lyric_env_*`).
//!
//! Scope: variable get/set, the current working directory, the
//! command-line arguments (`slice[String]` rides the shared list repr,
//! D-N-015), the app base directory, and the two runtime-identity
//! probes (below), and `hostExit` over libc `exit(3)`.  `hostExit`'s
//! `Never` result has no native codegen lowering yet (issue #6901: any
//! function returning `Never` fails `Lyric.LlvmCodegen` with "this type
//! form is not yet supported"), so `Std.Environment.exitCode` stays
//! compile-time-unreachable on this target until that lands; the twin is
//! declared with the managed twins' exact signature so `Std.Environment`
//! type-checks in the native bundle (#7933).
//!
//! `hostAppBaseDirectory` (issue #6937) resolves `/proc/self/exe` via
//! `lyric_env_app_base_directory_ok` — Linux only (this project's only
//! CI target); the BSD/macOS equivalent
//! (`_NSGetExecutablePath`/`sysctl KERN_PROC_PATHNAME`) is unverified
//! and falls back to `""`, matching the empty-means-unavailable
//! convention `hostRuntimeDirectory`/`hostRuntimeIdentifier` already
//! use below.
//!
//! `hostRuntimeDirectory`/`hostRuntimeIdentifier` both return `""`
//! unconditionally: `Std.Environment`'s own public doc comments already
//! document empty string as a VALID, anticipated value for a target
//! with no .NET-runtime-shared-framework concept — `runtimeDirectory`'s
//! own comment says "May return an empty string in native-AOT
//! scenarios", and `runtimeIdentifier`'s says the JVM twin already
//! returns `""` for the identical "no .NET RID equivalent here" reason.
//! Native is exactly that case, so this is a faithful implementation of
//! an already-specified contract, not an ad hoc shortcut.
@axiom("POSIX environment calls via lyric-rt conform to their documented contracts")
@io
package Std.EnvironmentHost

import Std.Core

extern func toC(s: String): NativePtr[Byte] = "lyric_string_to_cstring"

extern func freeC(p: NativePtr[Byte]): Unit = "lyric_cstring_free"

extern func rtEnvGetOk(name: NativePtr[Byte], outp: NativePtr[String]): Int = "lyric_env_get_ok"

extern func rtEnvSet(name: NativePtr[Byte], value: NativePtr[Byte]): Int = "lyric_env_set"

extern func rtEnvIsWindows(): Int = "lyric_env_is_windows"

extern func rtEnvCwdOk(outp: NativePtr[String]): Int = "lyric_env_cwd_ok"

extern func rtEnvAppBaseDirectoryOk(outp: NativePtr[String]): Int = "lyric_env_app_base_directory_ok"

// Fresh owned list of the argv strings captured by the synthesised C
// main (lyric_args_set); the shared list repr IS the slice repr on
// this target (D-N-015).
extern func rtArgsGet(): slice[String] = "lyric_args_get"

// Console output is unbuffered on this target (`lyric_console_write*` write
// straight to the fd), so `exit(3)` loses no pending output.
extern func rtExit(code: Int): Unit = "exit"

@unsafe_ffi
pub func hostGetVarOpt(key: in String): Option[String] {
  var value: String = ""
  val c = toC(key)
  val rc = rtEnvGetOk(c, nativeAddrOf(value))
  freeC(c)
  if rc == 0 {
    Some(value = value)
  } else {
    None
  }
}

@unsafe_ffi
pub func hostSetEnvironmentVariable(key: in String, value: in String): Unit {
  // setenv(3) failures (EINVAL on an empty or '='-containing name,
  // ENOMEM) are absorbed to keep the managed twin's Unit surface — a
  // BCL-verified behaviour (#7546): `System.Environment
  // .SetEnvironmentVariable(key, "")` on .NET sets the variable to an
  // empty string, it does NOT remove it, and neither does this twin nor
  // the JVM kernel's overlay.
  val ck = toC(key)
  val cv = toC(value)
  val _ignored = rtEnvSet(ck, cv)
  freeC(cv)
  freeC(ck)
}

@unsafe_ffi
pub func hostCurrentDirectory(): String {
  var cwd: String = ""
  val rc = rtEnvCwdOk(nativeAddrOf(cwd))
  if rc == 0 {
    cwd
  } else {
    // getcwd(3) only fails environmentally (unlinked cwd, allocation
    // failure); the managed twin throws there too, so panicking is the
    // parity behaviour.
    panic("Std.EnvironmentHost: cannot determine the current working directory")
  }
}

// The program's own arguments: the runtime's list starts with `argv[0]`, which
// no other target reports (#9378).
pub func hostGetCommandLineArgs(): slice[String] {
  val all = rtArgsGet()
  if all.length == 0 {
    all
  } else {
    all.slice(1, all.length)
  }
}

// Terminates the process.  `exit(3)` does not return; the panic only
// gives the body its `Never` type.
pub func hostExit(code: in Int): Never {
  rtExit(code)
  panic("Std.Environment.exitCode: exit(3) returned")
}

/// Directory containing the running executable (issue #6937), matching
/// .NET's `System.AppContext.BaseDirectory` contract — see the module
/// header for the Linux-only scope and the `""` fallback on other
/// platforms or readlink/basename failure.
@unsafe_ffi
pub func hostAppBaseDirectory(): String {
  var dir: String = ""
  val rc = rtEnvAppBaseDirectoryOk(nativeAddrOf(dir))
  if rc == 0 {
    dir
  } else {
    ""
  }
}

/// See the module header: native has no .NET shared-framework concept,
/// so this always returns `""` — a value `Std.Environment
/// .runtimeDirectory`'s own doc comment already documents as valid for
/// exactly this case.
pub func hostRuntimeDirectory(): String {
  ""
}

/// See the module header: native has no .NET runtime identifier, so
/// this always returns `""` — the same "no equivalent here" contract
/// the JVM twin already documents for `Std.Environment
/// .runtimeIdentifier`.
pub func hostRuntimeIdentifier(): String {
  ""
}

// True when lyric-rt was built for Windows (a compile-time property of the
// runtime this program links against).
pub func hostIsWindows(): Bool {
  rtEnvIsWindows() != 0
}
