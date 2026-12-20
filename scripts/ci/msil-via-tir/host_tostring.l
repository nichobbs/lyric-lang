package HostToStringFixture

import Std.Time

extern type Dec = "System.Decimal"

func stamp(ms: in Long): String {
  toString(fromEpochMillis(ms))
}

// The rendering `1234.50` is the lowering's invariant culture (`IFormattable.ToString(null, CultureInfo.InvariantCulture)`, D1363), whatever
// the process culture is.  `Dec.Parse` reads under the process culture, so the input needs a `.` decimal separator: the CI runners run under
// the invariant culture, and a run under a comma culture would parse `1234.50` as 123450.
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
