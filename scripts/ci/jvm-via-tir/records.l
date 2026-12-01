//! records.l - records lowered from TIR on the JVM (docs/70 phase 4b, D934): construction, field reads,
//! nested records, `.copy` and assignment to a `var` field of a `ref record`.  `jvm-via-tir-e2e.sh` runs it both ways.
package RecordsViaTirJvm

import Std.Core
import Std.Console as Console

record Point {
  x: Int
  y: Int
}

record Person {
  name: String
  age: Int
}

record Line {
  a: Point
  b: Point
}

ref record Counter {
  var n: Int
}

func mkPoint(a: in Int, b: in Int): Point {
  Point(x = a, y = b)
}

func sumPoint(p: in Point): Int {
  p.x + p.y
}

func shift(p: in Point, dx: in Int): Point {
  p.copy(x = p.x + dx)
}

func greeting(p: in Person): String {
  "hi " + p.name
}

func older(p: in Person): Person {
  p.copy(age = p.age + 1)
}

func length2(l: in Line): Int {
  sumPoint(l.a) + sumPoint(l.b)
}

func tally(start: in Int): Int {
  val c = Counter(n = start)
  c.n = c.n + 1
  c.n = c.n * 2
  c.n
}

func main(): Unit {
  val p = mkPoint(3, 4)
  Console.println(sumPoint(p).toString())
  Console.println(sumPoint(shift(p, 10)).toString())
  Console.println(greeting(Person(name = "ann", age = 30)))
  Console.println(older(Person(name = "bob", age = 41)).age.toString())
  Console.println(length2(Line(a = mkPoint(1, 2), b = mkPoint(5, 6))).toString())
  Console.println(tally(4).toString())
}
