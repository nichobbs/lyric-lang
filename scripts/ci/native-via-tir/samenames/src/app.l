package Same.App
import Same.A
import Same.B
import Std.Console as Console
func main(): Unit {
  println(toString(Same.A.run()))
  println(toString(Same.B.run()))
}
