//! enums.l - enum values, equality and matches lowered from TIR on the JVM (docs/70 phase 4b, D944): an enum is a
//! class with one static instance per case; a case pattern compares the reference.  `jvm-via-tir-e2e.sh` runs it both ways.
package EnumsViaTirJvm

import Std.Core
import Std.Console as Console

enum Color {
  case Red
  case Green
  case Blue
}

func code(c: in Color): Int {
  match c {
    case Red -> 10
    case Green -> 20
    case Blue -> 30
  }
}

func next(c: in Color): Color {
  match c {
    case Red -> Green
    case Green -> Blue
    case Blue -> Red
  }
}

func isRed(c: in Color): Bool {
  c == Red
}

func differs(a: in Color, b: in Color): Bool {
  a != b
}

func main(): Unit {
  Console.println(code(Red).toString())
  Console.println(code(next(Red)).toString())
  Console.println(code(next(next(Green))).toString())
  Console.println(isRed(Red).toString())
  Console.println(isRed(Blue).toString())
  Console.println(differs(Green, Green).toString())
  Console.println(differs(Green, Blue).toString())
}
