//! option_eq.l - `==` and `!=` on instances of a generic union (`Option[Int]`, `Option[String]`) lower from TIR as the structural
//! `Object.Equals` the case classes override (D1277).
package OptionEqViaTir

import Std.Core
import Std.Console as Console

func same(a: in Option[Int], b: in Option[Int]): Bool {
  a == b
}

func differs(a: in Option[String], b: in Option[String]): Bool {
  a != b
}

func main(): Unit {
  Console.println(toString(same(Some(value = 1), Some(value = 1))))
  Console.println(toString(same(Some(value = 1), Some(value = 2))))
  Console.println(toString(same(None, None)))
  Console.println(toString(same(Some(value = 1), None)))
  Console.println(toString(differs(Some(value = "a"), None)))
  Console.println(toString(differs(Some(value = "a"), Some(value = "a"))))
}
