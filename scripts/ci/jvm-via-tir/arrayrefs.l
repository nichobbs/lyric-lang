//! arrayrefs.l - by-reference array elements and arrays lowered from TIR on the JVM (docs/70 phase 4b, D1084): an element
//! `a[i]` passed as an `out` or `inout` argument is a place over (array, index); an `out` or `inout` parameter of an
//! `array[N, T]` type is a `Lyric$Ref$L` whose value is the typed array.
package Fixtures.ArrayRefsViaTir

import Std.Core
import Std.Console as Console

func bump(n: inout Int, by: in Int): Unit {
  n = n + by
}

func rename(s: inout String): Unit {
  s = s + "!"
}

func elems(): Int {
  var a: array[3, Int] = [1, 2, 3]
  bump(a[1], 10)
  var i = 2
  bump(a[i], 100)
  a[0] + a[1] + a[2]
}

func listElems(): String {
  var a: array[2, String] = ["x", "y"]
  rename(a[1])
  a[0] + a[1]
}

func refill(a: inout array[3, Int]): Unit {
  a[0] = 7
  a[2] = 9
}

func replace(a: out array[3, Int]): Unit {
  a = [4, 5, 6]
}

func viaParams(): Int {
  var a: array[3, Int] = [1, 2, 3]
  refill(a)
  var b: array[3, Int] = [0, 0, 0]
  replace(b)
  a[0] + a[1] + a[2] + b[0] + b[1] + b[2]
}

func passOn(a: inout array[3, Int]): Unit {
  refill(a)
  bump(a[1], 1000)
}

func viaPassOn(): Int {
  var a: array[3, Int] = [1, 2, 3]
  passOn(a)
  a[0] + a[1] + a[2]
}

func atVar(a: in array[3, Int], k: in Int): Int {
  1 + a[k] + 2 * a[k - 1]
}

func main(): Int {
  Console.println(toString(elems()))
  Console.println(listElems())
  Console.println(toString(viaParams()))
  Console.println(toString(viaPassOn()))
  val v: array[3, Int] = [10, 20, 30]
  Console.println(toString(atVar(v, 2)))
  0
}
