//! strsearch.l - the raw `String` searches and the Unicode forms, lowered from TIR (docs/70 phase 4b, D1050):
//! `indexOf` and `lastIndexOf` (`-1` when absent, without `import Std.String`), `codeUnitAt` and NFC `normalize` and
//! `isNormalized`.
package StrSearchViaTir

import Std.Core
import Std.Console as Console

func firstDot(s: in String): Int {
  s.indexOf(".")
}

func lastDot(s: in String): Int {
  s.lastIndexOf(".")
}

func unitSum(s: in String): Int {
  var total = 0
  for i in 0 .. s.length {
    total = total + s.codeUnitAt(i)
  }
  total
}

func composed(s: in String): String {
  s.normalize()
}

func isComposed(s: in String): Bool {
  s.isNormalized()
}

func main(): Unit {
  Console.println(firstDot("a.b.c").toString())
  Console.println(lastDot("a.b.c").toString())
  Console.println(firstDot("abc").toString())
  Console.println(lastDot("abc").toString())
  Console.println(unitSum("AB").toString())
  Console.println(composed("e\u{0301}").length.toString())
  Console.println(isComposed("e\u{0301}").toString())
  Console.println(isComposed("abc").toString())
}
