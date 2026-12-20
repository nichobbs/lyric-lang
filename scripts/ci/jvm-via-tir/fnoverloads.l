//! fnoverloads.l - functions of one name that differ in parameter count (docs/70 phase 4b part 13, D1261): a call is linked by the
//! parameter count of the overload the checker chose, including when the other fills its parameters from defaults.
package FnOverloadsViaTirJvm

import Std.Core
import Std.Console as Console

func f(x: in Int, y: in Int = 1): Int {
  x + y
}

func f(x: in Int, y: in Int = 10, z: in Int = 100): Int {
  x + y + z
}

func g(a: in Int): Int {
  f(a)
}

func k(a: in Int, b: in Int): Int {
  3000 + a + b
}

func k(a: in Int, b: in Int = 1, c: in Int = 2): Int {
  4000 + a + b + c
}

func main(): Unit {
  Console.println(toString(g(5)))
  Console.println(toString(f(1, 2)))
  Console.println(toString(f(1, 2, 3)))
  Console.println(toString(k(1, 2)))
  Console.println(toString(k(1)))
}
