//! std/regex.l — Public Std.Regex API.
//!
//! Builds a safe, ReDoS-resistant regex surface over Std.RegexHost.
//! Every compiled pattern carries a 1-second match timeout by default.
//! Use `compileWithTimeout` to override.  Result-prefixed functions map
//! timeout and invalid-pattern exceptions to typed errors instead of
//! letting them propagate as unhandled panics.
//!
//! ReDoS posture:
//!   .NET — RegexMatchTimeoutException fires after the configured deadline.
//!   JVM  — java.util.regex has no timeout mechanism of its own; the kernel
//!          (std/_kernel_jvm/regex_host.l, #1103/#7283) matches over an input
//!          view whose reads check the deadline, so `TimedOut` fires here
//!          too and the runaway match is stopped, not left running.
//!
//! Recommended usage for user-controlled patterns: tryCompile + tryIsMatch.
//! Hard-coded, non-backtracking patterns can use compile + isMatch directly.
//!
//! Group captures are not exposed.  Use isMatch for boolean checks, tryIsMatch for the ReDoS-safe path and
//! `Std.RegexSafe.tryMatchOne` for the position and text of the first match.
@runtime_checked
@pure
package Std.Regex

import Std.Core
import Std.RegexHost as RxHost

// ─── Error type ──────────────────────────────────────────────────────────────
/// Errors returned by the Result-shaped regex API.
@stable(since = "1.0")
pub union RegexError {
  /// The regex engine exceeded the pattern's match timeout.  The usual
  /// root cause is catastrophic backtracking on adversarial input.
  case TimedOut(message: String)
  /// The pattern string is syntactically invalid, or another unexpected
  /// BCL/JVM exception was thrown during compilation or matching.
  case InvalidPattern(message: String)
}

/// Format a `RegexError` as a human-readable string.
@stable(since = "1.0")
pub func errorMessage(e: in RegexError): String {
  match e {
    case TimedOut(m) -> "regex match timed out: " + m
    case InvalidPattern(m) -> "invalid regex pattern: " + m
  }
}

// ─── Match record ────────────────────────────────────────────────────────────
/// The first match of a search.  `index` and `length` are positions in the units of the target's `String`
/// (UTF-16 units on dotnet and the JVM, UTF-8 bytes on native), so `input.substring(m.index, m.length)` is
/// `m.value`.  A search that finds nothing has `success = false`, zero positions and an empty `value`.
@stable(since = "1.0")
pub record Match {
  success: Bool
  index: Int
  length: Int
  value: String
}

// ─── Opaque handle ───────────────────────────────────────────────────────────
/// A compiled regular expression with an embedded match timeout.
///
/// Obtain via `compile` or `compileWithTimeout`.  Pass to `isMatch`,
/// `replace`, or the Result-returning `try*` variants.  The timeout is
/// baked in at compile time; every match operation automatically enforces it.
@stable(since = "1.0")
pub opaque type CompiledRegex {
  handle: RxHost.Regex
}

// ─── Compilation ─────────────────────────────────────────────────────────────
/// Compile a regex pattern with the default 1-second match timeout.
///
/// Throws on invalid pattern syntax.  For user-controlled patterns use
/// `tryCompile` instead.
@stable(since = "1.0")
pub func compile(pattern: in String): CompiledRegex {
  CompiledRegex(handle = RxHost.hostCompile(pattern))
}

/// Compile a regex pattern with a custom timeout in seconds.
///
/// `seconds` must be positive, and no more than ~24.8 days (the largest
/// value .NET's `Regex` timeout can hold: `Int32.MaxValue` milliseconds).
/// Typical values: 5.0 for interactive workloads, 60.0 for long-running
/// batch pipelines.
@stable(since = "1.0")
pub func compileWithTimeout(pattern: in String, seconds: in Double): CompiledRegex
  requires: seconds > 0.0 and seconds <= 2147483.0
{
  CompiledRegex(handle = RxHost.hostCompileWithTimeout(pattern, seconds))
}

/// Compile a regex pattern, returning `Err(InvalidPattern)` on invalid syntax.
///
/// Use this when the pattern comes from outside the program (config file,
/// network input, user-typed search box).
@stable(since = "1.0")
pub func tryCompile(pattern: in String): Result[CompiledRegex, RegexError] {
  try {
    Ok(value = compile(pattern))
  } catch Bug as b {
    Err(error = InvalidPattern(message = b.message))
  }
}

// ─── Boolean match ────────────────────────────────────────────────────────────
/// Return true when `input` contains at least one match for `r`.
///
/// Throws `Bug` on timeout (use `tryIsMatch` for Result behaviour).
@stable(since = "1.0")
pub func isMatch(r: in CompiledRegex, input: in String): Bool {
  RxHost.hostIsMatch(r.handle, input)
}

/// Return true / false, or `Err(TimedOut)` when the match exceeds the
/// compiled timeout.
@stable(since = "1.0")
pub func tryIsMatch(r: in CompiledRegex, input: in String): Result[Bool, RegexError] {
  try {
    Ok(value = RxHost.hostIsMatch(r.handle, input))
  } catch Bug as b {
    Err(error = classifyBug(b.typeName, b.message))
  }
}

// ─── Replace ─────────────────────────────────────────────────────────────────
/// Replace every match of `r` in `input` with `replacement`.
///
/// Throws `Bug` on timeout (use `tryReplace` for Result behaviour).
@stable(since = "1.0")
pub func replace(r: in CompiledRegex, input: in String, replacement: in String): String {
  RxHost.hostReplace(r.handle, input, replacement)
}

/// Replace every match, or `Err(TimedOut)` on regex-engine overrun.
@stable(since = "1.0")
pub func tryReplace(r: in CompiledRegex, input: in String, replacement: in String): Result[String, RegexError] {
  try {
    Ok(value = RxHost.hostReplace(r.handle, input, replacement))
  } catch Bug as b {
    Err(error = classifyBug(b.typeName, b.message))
  }
}

// ─── Private helpers ─────────────────────────────────────────────────────────
func classifyBug(typeName: in String, message: in String): RegexError {
  if RxHost.hostIsTimeout(typeName, message) {
    TimedOut(message = message)
  } else {
    InvalidPattern(message = message)
  }
}

/// True when `msg` is the message of a regex time-out.  Only the start of the message is read, so a pattern
/// or a replacement that mentions a time-out is not taken for one.  A caller that has the caught `Bug`
/// should use the `try*` functions, which also check the exception type.
@stable(since = "1.0")
pub func isTimeout(msg: in String): Bool {
  RxHost.hostIsTimeout("", msg)
}
