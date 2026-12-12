package HostToStringFixture

import Std.Time

extern type Dec = "System.Decimal"

func stamp(ms: in Long): String {
  toString(fromEpochMillis(ms))
}

func money(s: in String): String {
  val d = Dec.Parse(s)
  toString(d)
}

func main(): Int {
  println(stamp(0))
  println(stamp(86400000))
  println(money("1234.50"))
  0
}
