//! builtins2.l - the `Option[Int]` spelling of `String.indexOf` and `lastIndexOf` (`import Std.String`), `Char.toInt`,
//! `List.toArray` and the `message` and `typeName` of a caught exception, lowered from TIR on dotnet (docs/70 phase 4c, D1107);
//! `msil-via-tir-e2e.sh` runs it both ways.
package Builtins2ViaTirMsil

import Std.Core
import Std.Collections
import Std.String

func find(s: in String, sub: in String): Int {
  match s.indexOf(sub) {
    case Some(i) -> i
    case None -> -1
  }
}

func findLast(s: in String, sub: in String): Int {
  match s.lastIndexOf(sub) {
    case Some(i) -> i
    case None -> -1
  }
}

func code(c: in Char): Int {
  c.toInt()
}

func total(xs: in List[Int]): Int {
  val arr = xs.toArray()
  var sum = 0
  var i = 0
  while i < arr.length {
    sum = sum + arr[i]
    i = i + 1
  }
  sum
}

func sized(n: in Int): Int {
  val xs: List[Int] = newListWithCapacity(n)
  xs.add(n)
  xs.add(2)
  xs[0] + xs[1]
}

func zeros(): Double {
  val n: Int = default()
  val d: Double = default()
  val b: Bool = default()
  if b {
    1.0
  } else {
    d + n.toDouble() + 0.5
  }
}

func words(xs: in List[String]): String {
  val arr = xs.toArray()
  var res = ""
  for w in arr {
    res = res + w + ","
  }
  res
}

func risky(n: in Int): String {
  try {
    if n > 1 {
      panic("too big: " + toString(n))
    }
    "fine"
  } catch Exception as ex {
    ex.message
  }
}

func main(): Unit {
  println(find("hello world", "o w"))
  println(find("hello", "z"))
  println(findLast("a-b-c", "-"))
  println(findLast("abc", "-"))
  println(code('A'))
  val xs: List[Int] = newList()
  xs.add(3)
  xs.add(4)
  println(total(xs))
  val ws: List[String] = newList()
  ws.add("p")
  ws.add("q")
  println(words(ws))
  println(sized(5))
  println(zeros())
  println(risky(1))
  println(risky(5))
}
