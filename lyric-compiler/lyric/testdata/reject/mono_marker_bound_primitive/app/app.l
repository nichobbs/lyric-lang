package App

func sub2[T](a: in T, b: in T): T
  where T: Sub
{
  a - b
}

func outer[T](a: in T, b: in T): T
  where T: Add
{
  sub2(a, b)
}

func main(): Int {
  val s = outer("a", "b")
  println(s)
  0
}
