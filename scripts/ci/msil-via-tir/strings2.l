//! strings2.l - `String` search and rewrite members (`startsWith`, `endsWith`, `indexOf`, `replace`, `trim`, `toUpper`,
//! `toLower`), `==` on an enum of another package and element assignment on lists and maps, lowered from TIR on dotnet
//! (docs/70 phase 4c, D974); `msil-via-tir-e2e.sh` runs it both ways.
package Strings2ViaTirMsil

import Std.Collections
import Std.Http

func shout(s: in String): String {
  s.trim().toUpper()
}

func has(s: in String): Bool {
  s.startsWith("ab") and s.endsWith("yz")
}

func locate(s: in String, t: in String): Int {
  s.indexOf(t)
}

func swap(s: in String): String {
  s.replace("a", "b").toLower()
}

func isGet(m: in HttpMethod): Bool {
  m == HttpMethod.GET
}

func bump(): Int {
  val xs: List[Int] = newList()
  xs.add(1)
  xs.add(2)
  xs[1] = 40
  val m: Map[String, Int] = newMap()
  m.add("k", 1)
  m["k"] = xs[1] + 2
  m.count + xs[0] + xs[1]
}

func main(): Unit {
  println(shout("  hi  "))
  println(has("abcxyz"))
  println(has("abc"))
  println(locate("hello", "ll"))
  println(locate("hello", "zz"))
  println(swap("AaA"))
  println(isGet(HttpMethod.GET))
  println(isGet(HttpMethod.POST))
  println(bump())
}
