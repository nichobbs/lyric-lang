package ArrayDistinctOptionFixture

import Std.Core

type Cents = Int

func main(): Int {
  var prices: array[3, Cents]
  prices[1] = Cents(250)
  println(toString(prices[0].value) + "/" + toString(prices[1].value))
  val a: array[2, Option[Int]] = [Some(value = 7), None]
  val b: array[2, Option[Int]] = [Some(value = 7), None]
  val c: array[2, Option[Int]] = [None, None]
  println(toString(a == b))
  println(toString(a == c))
  0
}
