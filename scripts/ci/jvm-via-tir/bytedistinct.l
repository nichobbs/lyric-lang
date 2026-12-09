//! bytedistinct.l - `==`, `!=` and the orderings of a distinct type over `Byte`, lowered from TIR on the JVM (docs/70 phase 4b part 14, D1270):
//! the wrapped bytes are compared as the unsigned values they are, so `200` is above `100`.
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

func below(a: in Tag, b: in Tag): Bool {
  a < b
}

func main(): Int {
  Console.println(toString(same(Tag.from(200u8), Tag.from(200u8))))
  Console.println(toString(differ(Tag.from(200u8), Tag.from(7u8))))
  Console.println(toString(below(Tag.from(100u8), Tag.from(200u8))))
  Console.println(toString(below(Tag.from(200u8), Tag.from(100u8))))
  0
}
