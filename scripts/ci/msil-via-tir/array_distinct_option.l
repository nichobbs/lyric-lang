package ArrayDistinctOptionFixture

import Std.Core
import Std.Collections

type Cents = Int

func main(): Int {
  var prices: array[3, Cents]
  prices[1] = Cents(250)
  println(toString(prices[0].value) + "/" + toString(prices[1].value))
  val xs: List[Int] = [1, 2]
  val a: array[2, Option[List[Int]]] = [Some(value = xs), None]
  val b: array[2, Option[List[Int]]] = [Some(value = xs), None]
  val c: array[2, Option[List[Int]]] = [None, None]
  println(toString(a == b))
  println(toString(a == c))
  0
}
