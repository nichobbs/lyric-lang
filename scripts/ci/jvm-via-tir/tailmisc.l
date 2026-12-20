//! tailmisc.l - the single lowerings of the long tail of docs/70 phase 4b part 15 (D1300), from TIR on the JVM: `.toSlice()` of a
//! bracket literal (a slice, copied), a `Char` widened to `int` at a host member's parameter, and `toString` of a `Never` value
//! (code that does not run, behind a guard).
package TailMiscViaTir

import Std.Core
import Std.Console as Console

extern type JStringBuilder = "java.lang.StringBuilder"

func stop(msg: in String): Never {
  panic(msg)
}

func label(n: in Int): String {
  if n > 100 {
    return toString(stop("unreachable"))
  }
  "n=" + toString(n)
}

func charAtCode(): Char {
  val sb = JStringBuilder.new("")
  var i = 0
  while i < 97 {
    sb.append("x")
    i = i + 1
  }
  sb.append("Z")
  sb.charAt('a')
}

func main(): Unit {
  val a = [1, 2, 3].toSlice()
  Console.println(toString(a.length))
  Console.println(toString(a[2]))
  val names = (["a", "b"]).toSlice()
  Console.println(names[1])
  Console.println(label(4))
  Console.println(toString(charAtCode()))
}
