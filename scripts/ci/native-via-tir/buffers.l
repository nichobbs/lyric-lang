//! buffers.l - the built-in `buffer[T]` (docs/70 phase 4a, D899): element reads and writes with the bounds
//! check, copy on write against a second binding, `length`, `for x in b` over the buffer it started with while the
//! body writes, an `inout` buffer, `Std.Buffer`'s `grow`, `truncate` and `toSlice`, a `Float` buffer and a closure
//! that reads a `var` it captures, which sees an assignment made after the closure was built (#10539). `native-via-tir-e2e.sh` requires every function from TIR, the same output as the
//! AST path, and a clean AddressSanitizer run.
package BuffersViaTir

import Std.Core
import Std.Console as Console
import Std.Buffer

func fill(b: inout buffer[Int], n: in Int): Unit {
  var i = 0
  while i < n {
    b[i] = i * i
    i = i + 1
  }
}

func total(b: in buffer[Int]): Int {
  var s = 0
  for x in b {
    s = s + x
  }
  s
}

func main(): Unit {
  var a = filled(4, 0)
  fill(a, 4)
  val shared = a
  a[0] = 100
  a[1] += 5
  println(toString(shared[0]))
  println(toString(a[0]))
  println(toString(a[1]))
  println(toString(a.length))
  println(toString(total(a)))
  val g = grow(a, 6, 7)
  println(toString(g[5]))
  val t = toSlice(truncate(g, 2))
  println(toString(t.length))
  var c = filled(3, 1)
  var seen = 0
  for x in c {
    c[0] = c[0] + 10
    seen = seen + x
  }
  println(toString(seen))
  println(toString(c[0]))
  var f = filled(2, 1.5)
  f[1] = f[0] * 2.0
  println(toString(f[1]))
  var k = 3
  val readsK = { n: Int -> n + k }
  k = 4
  println(toString(readsK(10)))
}
