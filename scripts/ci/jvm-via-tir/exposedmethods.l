//! exposedmethods.l - the methods of an `exposed record`, lowered from TIR on the JVM (docs/70 phase 4b part 21, D1125): the method calls a
//! generic function, whose instance has no AST copy once the AST monomorphiser is skipped.
package ExposedMethodsViaTir

import Std.Core
import Std.Console as Console

func ident[T](x: in T): T = x

exposed record Point {
  x: Int
  y: Int

  func sum(self: in Point): Int {
    ident(self.x) + ident(self.y)
  }

  func label(self: in Point): String {
    ident("pt")
  }
}

func main(): Unit {
  val p = Point(x = 3, y = 4)
  Console.println(toString(p.sum()))
  Console.println(p.label())
}
