package AsyncInstanceRefused.App

async func fetchOne(): Int {
  return 7
}

async func viaValue[T](x: in T): T {
  val g = fetchOne
  val n = await g()
  println(n)
  return x
}

func main(): Int {
  println(await viaValue("a"))
  0
}
