//! list_tuples.l - a `List` of tuples as a parameter and a result, lowered from TIR on dotnet (docs/70 phase 4c part 17, D1315, #9738): the
//! AST lowering registers such a function's parameter and result as `object`, so the body narrows the parameter into a local and returns
//! the list as the `object` it declared.  `msil-via-tir-e2e.sh` runs it both ways.
package ListTuplesViaTirMsil

import Std.Core
import Std.Collections

func pairs(): List[(String, Int)] {
  val xs: List[(String, Int)] = newList()
  xs.add(("a", 1))
  xs.add(("b", 2))
  xs
}

func total(ps: in List[(String, Int)]): Int {
  var s = 0
  for (n, k) in ps {
    s = s + k
  }
  s
}

func names(ps: in List[(String, Int)]): String {
  var acc = ""
  for (n, k) in ps {
    acc = acc + n
  }
  acc
}

func main(): Int {
  val ps = pairs()
  println(toString(total(ps)))
  println(names(ps))
  0
}
