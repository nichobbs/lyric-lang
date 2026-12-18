//! std/_kernel/environment_host.l - trusted host boundary for process state.
//!
//! Environment variables, command-line arguments, and process exit are
//! host-global effects. Public wrappers in Std.Environment keep the
//! recoverable parts Result-based and make process termination explicit.
@axiom("System.Environment operations conform to their documented .NET contracts")
@io
package Std.EnvironmentHost

import Std.Core

extern type NetEnvironment = "System.Environment"

extern type NetAppContext = "System.AppContext"

extern type EnvDirectory = "System.IO.Directory"

extern type NetRuntimeEnv = "System.Runtime.InteropServices.RuntimeEnvironment"

extern type NetRuntimeInfo = "System.Runtime.InteropServices.RuntimeInformation"

extern type NetOperatingSystem = "System.OperatingSystem"

pub func hostGetEnvironmentVariable(key: in String): String? {
  NetEnvironment.GetEnvironmentVariable(key)
}

// The program's own arguments.  `GetCommandLineArgs()` starts with the host's
// path to the program (the assembly under `dotnet exec`, the executable under
// an apphost), which no other target reports (#9378).
pub func hostGetCommandLineArgs(): slice[String] {
  val all: slice[String] = NetEnvironment.GetCommandLineArgs()
  all.slice(1, all.length)
}

// Base directory of the host process — `System.AppContext.BaseDirectory`
// resolves to the entry-point assembly's directory, not the currently-
// executing assembly's directory (the two differ when a DLL is loaded
// from a different path than the apphost stub).  Native callers (the
// self-hosted MSIL bridge) walk up from here to find the
// `lyric-stdlib/std/` source tree at runtime — same convention the F#
// bootstrap `Lyric.Cli.SelfHostedBridge.findStdlibSources` used.
pub func hostAppBaseDirectory(): String {
  NetAppContext.BaseDirectory
}

// Current working directory of the process.  Used by the self-hosted
// compiler bridges as a fallback when `hostAppBaseDirectory()` doesn't
// resolve to a location with the stdlib in a known relative position
// (e.g. when running a compiled DLL from a temp directory under a
// development tree).
pub func hostCurrentDirectory(): String {
  EnvDirectory.GetCurrentDirectory()
}

// Directory of the active .NET runtime shared framework, e.g.
// `/usr/share/dotnet/shared/Microsoft.NETCore.App/10.0.x/`.  Used by
// the self-hosted metadata reader to discover the reference-pack root on
// installations where DOTNET_ROOT is unset and the root is not in the
// standard `/usr/share/dotnet` or `~/.dotnet` paths (e.g. Homebrew macOS).
// May return an empty string in native-AOT scenarios.
@axiom("System.Runtime.InteropServices.RuntimeEnvironment.GetRuntimeDirectory conforms to its documented .NET contract")
pub func hostRuntimeDirectory(): String {
  NetRuntimeEnv.GetRuntimeDirectory()
}

// The .NET runtime identifier of the running process (`"linux-x64"`,
// `"win-x64"`, `"osx-arm64"`, …).  Reads the static property
// `System.Runtime.InteropServices.RuntimeInformation.RuntimeIdentifier`.
// Always non-empty on .NET.
@axiom("System.Runtime.InteropServices.RuntimeInformation.RuntimeIdentifier conforms to its documented .NET contract")
pub func hostRuntimeIdentifier(): String {
  NetRuntimeInfo.RuntimeIdentifier
}

// Set a process-level environment variable.  Wraps
// `System.Environment.SetEnvironmentVariable(string, string)`.  The new
// value is visible to `GetEnvironmentVariable` in the same process and
// is inherited by any child processes spawned afterwards.  An empty
// `value` sets the variable to an empty string — verified against the
// real BCL (#7546): the two-argument overload has no way to remove a
// variable from a non-nullable `String` value, so `getVar` afterwards
// still reports `Ok("")`, not `Err(KeyNotFound)`.  The JVM and native
// kernel twins match this exactly.
pub func hostSetEnvironmentVariable(key: in String, value: in String): Unit {
  NetEnvironment.SetEnvironmentVariable(key, value)
}

// Terminates the current process. The BCL method is void; Lyric callers
// see Never because Environment.Exit does not return in practice.
pub func hostExit(code: in Int): Never {
  NetEnvironment.Exit(code)
  panic("Environment.Exit returned")
}

// =====================================================================
// Option seam — the exception-free surface both kernel twins implement
// (issue #4752): absent and error both surface as None here; the pure
// `Std.Environment` layer maps None to its Result error.
// =====================================================================
// The BCL returns null for an unset variable.  Lyric has no null
// pattern (`case null` parses as a catch-all binding under the
// self-hosted parser — issue #4775 — and the D107 Option-returning
// extern form cannot be compiled by the pinned F# mint seed), so
// unset is detected via `??` with a NUL-string marker: POSIX and
// Windows environment blocks are NUL-delimited, so no real value can
// ever equal "\0".
pub func hostGetVarOpt(key: in String): Option[String] {
  try {
    val v = hostGetEnvironmentVariable(key) ?? "\u{0000}"
    if v == "\u{0000}" {
      None
    } else {
      Some(value = v)
    }
  } catch Bug as _ {
    None
  }
}

// True when the process is running on Windows.  Wraps
// `System.OperatingSystem.IsWindows()`.
pub func hostIsWindows(): Bool {
  NetOperatingSystem.IsWindows()
}
