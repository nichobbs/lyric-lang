//! valueeq.l - `==` and `!=` on a record, a union and an option, lowered from TIR on the JVM (docs/70 phase 4b, D1220): value equality
//! through the package's `__lyricKeyEq`, as the AST lowering has it, not reference identity.
package Fixtures.ValueEqViaTir

import Std.Core
import Std.Console as Console

record Point {
  x: Int
  y: Int
}

union Shape {
  case Circle(r: Int)
  case Square(side: Int)
}

func samePoint(a: in Point, b: in Point): Bool = a == b

func diffPoint(a: in Point, b: in Point): Bool = a != b

func sameShape(a: in Shape, b: in Shape): Bool = a == b

func sameOpt(a: in Option[String], b: in Option[String]): Bool = a == b

func diffOpt(a: in Option[Bool], b: in Option[Bool]): Bool = a != b

func show(b: in Bool): String {
  if b {
    return "T"
  }
  "F"
}

func main(): Unit {
  Console.println(show(samePoint(Point(x = 1, y = 2), Point(x = 1, y = 2))))
  Console.println(show(samePoint(Point(x = 1, y = 2), Point(x = 2, y = 2))))
  Console.println(show(diffPoint(Point(x = 1, y = 2), Point(x = 1, y = 3))))
  Console.println(show(sameShape(Circle(r = 3), Circle(r = 3))))
  Console.println(show(sameShape(Circle(r = 3), Square(side = 3))))
  Console.println(show(sameOpt(Some(value = "a"), Some(value = "a"))))
  Console.println(show(sameOpt(Some(value = "a"), None)))
  Console.println(show(diffOpt(Some(value = true), Some(value = false))))
}
