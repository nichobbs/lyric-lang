//! externstubs_nullable.l - an `@externTarget` function with a nullable reference result stays on the AST front half (docs/70 phase
//! 4c part 9, D1163): the AST header declares it `object` where the TIR types give `String`, so the TIR stub does not agree and
//! the function is counted with its reason; the program runs the same.
package ExternStubsNullableViaTirMsil

import Std.Core

@externTarget("System.IO.Path.GetDirectoryName")
func dirOf(p: in String): String? = ()

func main(): Int {
  println(dirOf("a/b/c.txt") ?? "none")
  println(dirOf("") ?? "none")
  return 0
}
