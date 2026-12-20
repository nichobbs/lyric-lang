package AsyncPlainFixture

async func inc(n: in Int): Int {
  n + 1
}

async func twice(n: in Int): Int {
  val a = await inc(n)
  await inc(a)
}

func main(): Int {
  println(toString(inc(3)))
  val t = twice(7)
  println(toString(t))
  println(toString(inc(inc(6))))
  0
}
