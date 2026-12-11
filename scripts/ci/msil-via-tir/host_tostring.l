package HostToStringFixture

import Std.Time

func stamp(ms: in Long): String {
  toString(fromEpochMillis(ms))
}

func main(): Int {
  println(stamp(0))
  println(stamp(86400000))
  0
}
