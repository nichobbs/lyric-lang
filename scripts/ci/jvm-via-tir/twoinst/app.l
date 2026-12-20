package Ti.App
import Std.Core
import Ti.Lib

func main(): Int {
  val b: Box[Int] = Box(v = 3)
  println(toString(b.get()))
  val s: Box[String] = Box(v = "q")
  println(s.get())
  0
}
