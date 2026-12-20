//! bytedistinct.l - `==` and `!=` of a distinct type over `Byte`, lowered from TIR on the JVM (docs/70 phase 4b part 14, D1270):
//! the wrapped bytes are compared as the unsigned values they are, so `200` and `7` differ and `200` equals itself.
package Fixtures.ByteDistinctViaTir

import Std.Core
import Std.Console as Console

type Tag = Byte

func same(a: in Tag, b: in Tag): Bool {
  a == b
}

func differ(a: in Tag, b: in Tag): Bool {
  a != b
}

func main(): Int {
  Console.println(toString(same(Tag.from(200u8), Tag.from(200u8))))
  Console.println(toString(differ(Tag.from(200u8), Tag.from(7u8))))
  Console.println(toString(same(Tag.from(7u8), Tag.from(200u8))))
  0
}
