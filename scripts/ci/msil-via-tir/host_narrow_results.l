package HostNarrowResultsFixture

import Std.Core

extern type SByteT = "System.SByte"
extern type UInt32T = "System.UInt32"
extern type UInt16T = "System.UInt16"

func main(): Int {
  println(toString(SByteT.MinValue))
  println(toString(UInt16T.MaxValue))
  println(toString(UInt32T.Parse("4000000000")))
  println(toString(UInt32T.MaxValue))
  0
}
