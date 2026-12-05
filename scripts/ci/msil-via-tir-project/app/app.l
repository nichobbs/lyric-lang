//! app.l - the entry package of the two-package fixture of `msil-via-tir-project-e2e.sh` (docs/70 phase 4c, D975): calls the
//! library's generics at `Int`, `String`, the library's record and a record of its own, so the instances live in the
//! library's `__TirInstances` class and take a type of the calling package.
package MApp

import Std.Core
import Std.Console as Console
import MLib

record Local {
  tag: String
}

func describe(nm: in Namer, n: in Int): String {
  nm.name(n) + "!"
}

func build(): Namer {
  makeNamer("id-")
}

func main(): Unit {
  Console.println(toString(ident(41) + 1))
  Console.println(ident("s") + "t")
  Console.println(toString(sum(twiceId(Pt(x = 3, y = 4)))))
  Console.println(twiceId(Local(tag = "loc")).tag)
  Console.println(toString(firstOr(false, 1, 2)))
  Console.println(toString(shifted("x", 5)))
  Console.println(toString(sum(firstOr(true, Pt(x = 1, y = 1), Pt(x = 9, y = 9)))))
  Console.println(describe(build(), 7))
}
