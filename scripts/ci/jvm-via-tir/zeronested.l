//! zeronested.l - the zero value of an array of arrays of records, of records with an array field and of a distinct type over an array, lowered from TIR on the JVM (docs/70 phase 4b part 18, D1341): `Tir.Mono`
//! writes each row as a list literal of its own, and the longest array it writes out is 256 (an `array[256, Cell]` lowers).
package Fixtures.ZeroNestedViaTir

import Std.Core
import Std.Console as Console

record Cell {
  n: Int
}

ref record Bucket {
  hits: array[2, Int]
}

type Row = array[2, Int]

func buckets(): Int {
  var b: array[3, Bucket]
  b[1] = Bucket(hits = [4, 5])
  b[1].hits[1] + b[0].hits[0] + b[2].hits[1]
}

func rows(): Int {
  var r: array[2, Row]
  r[1] = Row.from([6, 7])
  r[1].value[1] + r[0].value[0]
}

func nested(): Int {
  var g: array[2, array[3, Cell]]
  g[1][2] = Cell(n = 5)
  g[1][2].n + g[0][0].n + g[1][0].n
}

func edge(): Int {
  var a: array[256, Cell]
  a[255] = Cell(n = 7)
  a[255].n + a[0].n
}

func main(): Unit {
  Console.println("nested=" + toString(nested()))
  Console.println("edge=" + toString(edge()))
  Console.println("buckets=" + toString(buckets()))
  Console.println("rows=" + toString(rows()))
}
