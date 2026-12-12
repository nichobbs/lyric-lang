package ImplicitAwaitOperand
import Std.Core

async func label(n: in Int): String { return "n" + n.toString() }
async func twice(n: in Int): Int { return n * 2 }
func plusOne(n: in Int): Int { n + 1 }

async func cases(): String {
  val operand = "<" + label(5) + ">"
  val argument = plusOne(twice(4))
  operand + " " + argument.toString()
}

func main(): Int {
  println(await cases())
  0
}
