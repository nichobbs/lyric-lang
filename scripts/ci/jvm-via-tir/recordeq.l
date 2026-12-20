//! recordeq.l - `==` written at a type parameter and met at a record, lowered from TIR on the JVM (docs/70 phase 4b part 14, D1264):
//! `Tir.Mono` calls the record's `__lyric_eq_` function, a function only the TIR has, so the code generator lowers it from the TIR
//! under its own name instead of walking only the AST's function list.
package Fixtures.RecordEqViaTir

import Std.Core
import Std.Console as Console

record Point {
  x: Int
  y: Int
}

func same[T](a: T, b: T): Bool {
  a == b
}

func main(): Int {
  Console.println(toString(same(Point(x = 1, y = 2), Point(x = 1, y = 2))))
  Console.println(toString(same(Point(x = 1, y = 2), Point(x = 2, y = 1))))
  0
}
