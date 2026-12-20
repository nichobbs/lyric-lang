package AsyncFuncValues.App

async func fetchOne(): Int {
  return 7
}

async func add(a: Int, b: Int): Int {
  return a + b
}

async func note(s: String): Unit {
  println(s)
}

async func plain(): Int {
  val g = fetchOne
  val n = await g()
  val h = add
  return n + await h(2, 3)
}

async func viaValue[T](x: in T): T {
  val g = fetchOne
  val n = await g()
  println(n)
  return x
}

async func unitValue(): Unit {
  val f = note
  await f("unit value")
}

async func implicitAwait(): Int {
  val g = fetchOne
  val t = g()
  return t + 1
}

func main(): Int {
  println(await implicitAwait())
  println(await plain())
  println(await viaValue("a"))
  await unitValue()
  0
}
