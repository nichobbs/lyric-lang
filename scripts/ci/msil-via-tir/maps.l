//! maps.l - host `Map` values (`newMap`, `add`, `set`, `containsKey`, `containsValue`, `remove`, `count`) and the `String`
//! members `substring` and `contains`, lowered from TIR on dotnet (docs/70 phase 4c, D973); `msil-via-tir-e2e.sh` runs it
//! both ways.
package MapsViaTirMsil

import Std.Collections

func tally(words: in List[String]): Map[String, Int] {
  val m: Map[String, Int] = newMap()
  for w in words {
    if m.containsKey(w) {
      m.set(w, 2)
    } else {
      m.add(w, 1)
    }
  }
  m
}

func sized(m: in Map[String, Int]): Int {
  m.count
}

func drop(m: in Map[String, Int], k: in String): Bool {
  m.remove(k)
}

func hasValue(m: in Map[String, Int], v: in Int): Bool {
  m.containsValue(v)
}

func head(s: in String, n: in Int): String {
  s.substring(0, n)
}

func tail(s: in String, n: in Int): String {
  s.substring(n)
}

func main(): Unit {
  val words: List[String] = newList()
  words.add("a")
  words.add("b")
  words.add("a")
  val m = tally(words)
  println(sized(m))
  println(m.containsKey("a"))
  println(m.containsKey("z"))
  println(hasValue(m, 2))
  println(hasValue(m, 7))
  println(drop(m, "a"))
  println(drop(m, "a"))
  println(sized(m))
  println(head("hello", 2))
  println(tail("hello", 3))
  println("hello".contains("ell"))
  println("hello".contains("xyz"))
}
