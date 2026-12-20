//! The a file of a two-file package.
package P.Multi

import Std.Core

record Item { n: Int }

func twice(i: in Item): Int = i.n * 2

func main(): Int {
  println(toString(twice(Item(n = 21))))
  println(toString(thrice(Item(n = 5))))
  0
}
