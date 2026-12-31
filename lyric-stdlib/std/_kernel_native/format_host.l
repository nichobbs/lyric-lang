//! std/_kernel_native/format_host.l - native-target number formatting.
//!
//! The `--target native` twin of `_kernel/format_host.l`, with the same
//! `Std.FormatHost` surface.  Only the specifiers `Std.Format` passes are
//! supported: "x" and "X" for `Int`, "F<n>" for `Double`.  Their output
//! matches .NET's invariant culture.  A native program has no other culture.
//!
//! Internal: only Std.Format should import this.
@axiom("lyric-rt lyric_double_format_fixed formats as documented in lyric_rt.h")
@pure
package Std.FormatHost

import Std.Core
import Std.String
import Std.Parse as Parse

/// The invariant culture, the only one there is on this target.
pub record CultureInfo {
  name: String
}

extern func rtDoubleFormatFixed(x: Double, decimals: Int): String = "lyric_double_format_fixed"

pub func hostInvariantCulture(): CultureInfo {
  CultureInfo(name = "")
}

func hexDigit(value: in Long, upper: in Bool): String {
  val digits = if upper { "0123456789ABCDEF" } else { "0123456789abcdef" }
  digits.substring(value.toInt(), 1)
}

/// Two's-complement hex of `n`, as `Int32.ToString("x")` writes it.
pub func hostIntToString(n: in Int, fmt: in String): String {
  if fmt != "x" and fmt != "X" {
    panic("Std.FormatHost (native): unsupported Int format specifier \"" + fmt + "\"; supported: x, X")
  }
  val upper = fmt == "X"
  var rest = if n < 0 { n.toLong() + 4294967296i64 } else { n.toLong() }
  var text = hexDigit(rest % 16i64, upper)
  rest = rest / 16i64
  while rest > 0i64 {
    text = hexDigit(rest % 16i64, upper) + text
    rest = rest / 16i64
  }
  text
}

pub func hostDoubleToString(x: in Double, fmt: in String, culture: in CultureInfo): String {
  if not fmt.startsWith("F") {
    panic("Std.FormatHost (native): unsupported Double format specifier \"" + fmt + "\"; supported: F<n>")
  }
  match Parse.parseOptInt(fmt.substring(1)) {
    case Some(decimals) -> rtDoubleFormatFixed(x, decimals)
    case None -> panic("Std.FormatHost (native): malformed Double format specifier \"" + fmt + "\"")
  }
}
