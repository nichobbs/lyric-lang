//! bufarrays.l - a buffer nested with an array copies on the first write to either level (D226, D1337): a copy of a buffer of arrays
//! shares its storage and a write through one handle copies the rows, a copy of an array of buffers shares each buffer in turn.
package BufArraysViaTir

import Std.Core
import Std.Console as Console
import Std.Buffer

func rowsOf(n: in Int, row: in array[2, Int]): buffer[array[2, Int]] {
  val b = filled(n, row)
  b
}

func writeThrough(): Int {
  val row: array[2, Int] = [0, 0]
  var rows = rowsOf(2, row)
  rows[0][1] = 5
  var dup = rows
  dup[0][0] = 9
  rows[0][0] + rows[0][1] * 10 + dup[0][0] * 100 + dup[0][1] * 1000
}

func arrayOfBuffers(): Int {
  var xs: array[2, buffer[Int]] = [filled(2, 1), filled(2, 2)]
  var ys = xs
  ys[0][0] = 7
  xs[1][1] = 8
  xs[0][0] + xs[1][1] * 10 + ys[0][0] * 100 + ys[1][1] * 1000
}

func main(): Unit {
  Console.println(toString(writeThrough()))
  Console.println(toString(arrayOfBuffers()))
}
