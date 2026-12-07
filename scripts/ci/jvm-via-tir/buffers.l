//! buffers.l - `buffer[T]` lowered from TIR on the JVM (D1246, docs/67 section 4.4): a buffer is a copy-on-write handle over a list, a copy
//! shares the storage and marks both handles, and a write meets a marked handle by taking a private copy.  Parameters, locals, results and
//! record fields of buffer type, element reads and writes (also compound and through `inout`), `for` over the value the loop started with,
//! and the `Std.Buffer` functions.
package BuffersViaTir

import Std.Core
import Std.Collections
import Std.Console as Console
import Std.Buffer

record Vec2 {
  x: Float
  y: Float
}

record Frame {
  var pixels: buffer[Int]
  var tag: Int
}

func sumOf(b: in buffer[Int]): Int {
  var t = 0
  for x in b {
    t = t + x
  }
  t
}

func bump(b: inout buffer[Int], i: in Int) {
  b[i] = b[i] + 10
}

func keep(b: in buffer[Int]): buffer[Int] {
  var c = b
  c[0] = 99
  c
}

func squares(n: in Int): buffer[Int] {
  var b = filled(n, 0)
  var i = 0
  while i < n {
    b[i] = i * i
    i = i + 1
  }
  b
}

func loopWrites(): Int {
  var b = squares(5)
  var t = 0
  for x in b {
    b[0] = 1000
    t = t + x
  }
  t * 10000 + b[0]
}

func firstOf[T](b: in buffer[T]): T
  where T: Plain
{
  b[0]
}

func main(): Unit {
  var a = filled(3, 1)
  var b = a
  b[0] = 50
  a[1] = 7
  Console.println(toString(a[0]) + " " + toString(a[1]) + " " + toString(b[0]) + " " + toString(b[1]))
  a[2] += 5
  bump(a, 2)
  Console.println(toString(a[2]) + " " + toString(sumOf(a)) + " " + toString(a.length))
  val k = keep(a)
  Console.println(toString(a[0]) + " " + toString(k[0]))
  Console.println(toString(loopWrites()))
  var f = Frame(pixels = a, tag = 1)
  a[0] = 40
  f.pixels[1] = 41
  Console.println(toString(f.pixels[0]) + " " + toString(f.pixels[1]) + " " + toString(a[0]))
  var vs = filled(2, Vec2(x = 0.0, y = 0.0))
  vs[1] = Vec2(x = 1.5, y = 2.5)
  Console.println(toString(vs[1].y) + " " + toString(firstOf(vs).x))
  val g = grow(squares(3), 5, -1)
  Console.println(toString(g.length) + " " + toString(g[2]) + " " + toString(g[4]) + " " + toString(toSlice(g).length))
  val s: slice[Int] = [4, 5, 6, 7]
  var fromS = fromSlice(s)
  fromS[0] = 0
  Console.println(toString(s[0]) + " " + toString(fromS[0]) + " " + toString(firstOf(fromS)))
}
