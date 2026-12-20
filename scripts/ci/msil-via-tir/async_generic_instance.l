package AsyncGenericInstance

import Std.Collections

async func identity[T](x: in T): T {
  return x
}

async func firstOf[T](xs: in slice[T], fallback: in T): T {
  if xs.length == 0 {
    return fallback
  }
  val head = await identity(xs[0])
  return head
}

async func run(): String {
  val n = await identity(41)
  val s = await identity("answer")
  val f = await firstOf(["x", "y"], "none")
  return s + " " + toString(n + 1) + " " + f
}

func main(): Int {
  println(await run())
  0
}
