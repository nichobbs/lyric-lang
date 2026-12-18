package App

// No expected function type fixes the type of `x` (T0231), at module level.
val f = { x -> false }

func main(): Unit {
  println("hi")
}
