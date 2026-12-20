//! erased_funcs.l - function values travel through erased positions from TIR (D1273): a `List` of functions, an `Option` of one, a
//! function that takes and returns a function, and a slice returned by a function value.
package ErasedFuncsViaTir

import Std.Core
import Std.Collections
import Std.Console as Console

func total(fs: in List[() -> Int]): Int {
  var t = 0
  for f in fs {
    t = t + f()
  }
  t
}

func pick(o: in Option[(Int) -> Int], n: in Int): Int {
  match o {
    case Some(f) -> f(n)
    case None -> 0 - 1
  }
}

func twice(f: in (Int) -> Int): (Int) -> Int {
  { x: Int -> f(f(x)) }
}

func parts(): () -> slice[Int] {
  { -> [1, 2, 3] }
}

func main(): Unit {
  val fs: List[() -> Int] = newList()
  fs.add({ -> 1 })
  fs.add({ -> 2 })
  Console.println(toString(total(fs)))
  Console.println(toString(pick(Some(value = { n: Int -> n + 1 }), 4)))
  Console.println(toString(pick(None, 4)))
  Console.println(toString(twice({ n: Int -> n * 3 })(2)))
  Console.println(toString(parts()().length))
}
