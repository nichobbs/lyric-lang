package AsyncGenericMore

import Std.Collections

record Point {
  x: Int
  y: Int
}

record Pair[A, B] {
  first: A
  second: B
}

async func pairOf[A, B](a: in A, b: in B): Pair[A, B] {
  return Pair(first = a, second = b)
}

async func discard[T](x: in T): Unit {
  val y = await pairOf(x, 1)
  println("discarded")
}

async func sumAll[T](xs: in slice[T], f: in (T) -> Int): Int {
  var total = 0
  var i = 0
  while i < xs.length {
    val one = await pairOf(f(xs[i]), i)
    total = total + one.first + one.second
    i = i + 1
  }
  return total
}

async func run(): String {
  val p = await pairOf(Point(x = 3, y = 4), "tag")
  await discard("once")
  await discard(7)
  val s = await sumAll([1, 2, 3], { n: Int -> n * 10 })
  return p.second + " " + toString(p.first.x + p.first.y) + " " + toString(s)
}

func main(): Int {
  println(await run())
  0
}
