package ImplLambdaStrict.App

import Std.Collections
import Std.Sort

interface Pager {
  async func page(first: in Int, ascending: in Bool): Int
}

record Store {
  base: Int
}

impl Pager for Store {
  async func page(first: in Int, ascending: in Bool): Int {
    val xs = [3, 1, 2]
    val ys = sort(xs, { a: Int, b: Int -> cmp(ascending, a, b) })
    return ys[0] + first + self.base
  }
}

func cmp(asc: in Bool, a: in Int, b: in Int): Int {
  if asc { a - b } else { b - a }
}

func main(): Int {
  val s = Store(base = 10)
  val p: Pager = s
  println(await p.page(100, true))
  0
}
