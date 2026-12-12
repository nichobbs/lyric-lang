package AsyncUnitFixture

async func tick(u: in Unit, n: in Int): Int {
  n + 1
}

async func two(n: in Int): Int {
  val a = await tick((), n)
  await tick((), a)
}

func main(): Int {
  val r = two(3)
  println(toString(r))
  0
}
