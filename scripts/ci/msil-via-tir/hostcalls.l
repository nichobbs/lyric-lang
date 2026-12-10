//! hostcalls.l - calls of host (CLR) members lowered from TIR on dotnet (docs/70 phase 4c, docs/66, D1134): a static method, a
//! constructor, an instance method, instance and static property reads and writes, each resolved from the host's metadata by the code the AST
//! lowering's auto-FFI call sites share, with the arguments lowered in place; a `Char` result carries the surrogate guard the plan
//! names (D1314); a host `Single` as `Float`, a host enum as `Int` and a nullable `String` result (D1315).
package HostCallsViaTirMsil

import Std.Core
import Std.Console as Console

extern type Math = "System.Math"

extern type Builder = "System.Text.StringBuilder"

extern type Path = "System.IO.Path"

extern type Env = "System.Environment"

extern type NetChar = "System.Char"

extern type Bits = "System.BitConverter"

extern type Dow = "System.DayOfWeek"

extern type UInfo = "System.Globalization.CharUnicodeInfo"

func larger(a: in Int, b: in Int): Int {
  Math.Max(a, b)
}

func magnitude(a: in Long): Long {
  Math.Abs(a)
}

func joined(): String {
  val sb = Builder.new()
  sb.Append("ab")
  sb.Append("cd")
  sb.ToString()
}

func sized(): Int {
  val sb = Builder.new()
  sb.Append("hello")
  sb.Length
}

func shortened(): Int {
  val sb = Builder.new()
  sb.Append("hello")
  sb.Length = 2
  sb.Length
}

func exitCodeDefault(): Int {
  Env.ExitCode = 0
  Env.ExitCode
}

func fileOf(p: in String): String {
  Path.GetFileName(p)
}

func upper(c: in Char): Char {
  NetChar.ToUpperInvariant(c)
}

func envMissing(): String? {
  Env.GetEnvironmentVariable("LYRIC_MSIL_VIA_TIR_SURELY_UNSET")
}

func floatBits(x: in Float): Int {
  Bits.SingleToInt32Bits(x)
}

func bitsFloat(b: in Int): Float {
  Bits.Int32BitsToSingle(b)
}

func category(c: in Char): Int {
  UInfo.GetUnicodeCategory(c)
}

func daysDiffer(): Bool {
  Dow.Sunday != Dow.Monday
}

func sameDay(): Bool {
  Dow.Sunday == Dow.Sunday
}

func main(): Int {
  Console.println(toString(larger(3, 9)))
  Console.println(toString(magnitude(0 - 5)))
  Console.println(joined())
  Console.println(toString(sized()))
  Console.println(fileOf("/a/b/c.txt"))
  Console.println(toString(shortened()))
  Console.println(toString(exitCodeDefault()))
  Console.println(toString(upper('q')))
  Console.println(envMissing() ?? "unset")
  Console.println(toString(floatBits(1.5)))
  Console.println(toString(bitsFloat(1069547520)))
  Console.println(toString(category('A')))
  Console.println(toString(daysDiffer()))
  Console.println(toString(sameDay()))
  return 0
}
