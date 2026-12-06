//! externstubs_nullable.l - an `@externTarget` function with a nullable reference result lowers from its TIR types (docs/70 phase
//! 4c part 9, D1163): the wrapper's header, which the AST lowering still supplies, declares the result `object` and the member's
//! own type is the reference.  The caller stays on the AST path until headers come from TIR (its call result is `object` where the
//! TIR gives `String`); the program runs the same.
package ExternStubsNullableViaTirMsil

import Std.Core

@externTarget("System.IO.Path.GetDirectoryName")
func dirOf(p: in String): String? = ()

func main(): Int {
  println(dirOf("a/b/c.txt") ?? "none")
  println(dirOf("") ?? "none")
  return 0
}
