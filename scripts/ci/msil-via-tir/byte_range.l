//! byte_range.l - an inline range over `Byte`, lowered from TIR (D1482): a `Byte` is the canonical 0..255 `Int`, so a value above 127 still compares in range.
//! Only the via-TIR build is run: the violation text names a bound as the value (`100`), the AST lowering as the source spells it (`100u8`).
package Fixtures.ByteRangeViaTir

import Std.Core
import Std.Console as Console

func hi(x: in Byte range 100u8 ..= 250u8): Byte {
  x
}

func checked(n: in Byte): Byte {
  val r: Byte range 5u8 ..= 200u8 = n
  r
}

func main(): Int {
  Console.println(toString(hi(200u8)))
  Console.println(toString(checked(150u8)))
  Console.println(toString(hi(99u8)))
  0
}
