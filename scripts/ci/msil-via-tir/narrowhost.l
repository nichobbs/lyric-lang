//! narrowhost.l - an `Int` or `Long` passed to a host integer Lyric has no type for (`SByte`, `Int16`, `UInt16`, `UInt32`, `UInt64`), lowered from TIR on dotnet
//! (docs/70 phase 4c part 26, D1451): the argument is narrowed with a range check, so a value outside the parameter's range throws and the process exits 134
//! as the AST build does (#8482).  `msil-via-tir-e2e.sh` runs it both ways.
package NarrowHostViaTir

import Std.Core
import Std.Console as Console

extern type SByteT = "System.SByte"
extern type Int16T = "System.Int16"
extern type UInt16T = "System.UInt16"
extern type UInt32T = "System.UInt32"
extern type UInt64T = "System.UInt64"

func main(): Unit {
  Console.println(toString(SByteT.IsNegative(-1)))
  Console.println(toString(SByteT.IsNegative(127)))
  Console.println(toString(Int16T.IsNegative(-5)))
  Console.println(toString(UInt16T.IsEvenInteger(4)))
  Console.println(toString(UInt32T.IsPow2(8)))
  Console.println(toString(UInt32T.IsPow2(2147483648i64)))
  Console.println(toString(UInt64T.IsPow2(1024i64)))
  Console.println(toString(UInt64T.IsPow2(-1)))
  val tooBig = 40000
  Console.println(toString(Int16T.IsNegative(tooBig)))
}
