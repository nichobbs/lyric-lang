package RestoredApp

import Std.Core
import RestoredLib

record IntBox {
  v: Int
}

impl Holder[Int] for IntBox {
  func get(self: in IntBox): Int = self.v
}

record Printer {
  tag: Int
}

impl Sink for Printer {
  func send(self: in Printer, s: in String): Unit = println(s)
}

func bump(h: in Holder[Int]): Int = h.twice(h.get() + 1)

func main(): Int {
  val b: Box[Int] = wrap(3)
  println(toString(b.get()))
  println(toString(unwrap(b.replace(7))))
  val s: Box[String] = Box(v = "q")
  println(s.get())
  val ib = IntBox(v = 4)
  println(toString(readIt(ib)))
  println(toString(bump(ib)))
  println(toString(ib.twice(9)))
  println(toString(levelOf(consume(newTank("t", 10), 4))))
  val pr = Printer(tag = 1)
  println(toString(runBoth("abc", pr, { s: String -> s.length })))
  println(toString(runBoth(5, pr, { x: Int -> x + 1 })))
  val ec = Echo(prefix = "e:")
  ec.send("hi")
  0
}
