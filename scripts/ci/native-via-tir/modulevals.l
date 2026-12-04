package ModuleVals

import Std.Core
import Std.Console

func twice(n: in Int): Int = n * 2

// Literal initialisers are inlined at each use, at the declared width.
val LIT_INT: Int = 5
val LIT_LONG: Long = 7
val LIT_NEG: Int = -3
val LIT_NEG_LONG: Long = -9
val LIT_BYTE: Byte = 200u8
val LIT_DOUBLE: Double = 2.5
val LIT_NEG_DOUBLE: Double = -0.5
val LIT_CHAR: Char = 'q'
val LIT_BOOL: Bool = true
val LIT_TEXT: String = "lit"

// Any other initialiser runs once, on first read, in dependency order: a value that reads another value, one
// that calls a function, and one that builds a String.
val CALLED: Int = twice(LIT_INT) + 1
val CHAINED: Int = CALLED + 10
val TEXT: String = "x" + "y"

func main(): Int {
  println(toString(LIT_INT) + " " + toString(LIT_LONG) + " " + toString(LIT_NEG) + " " + toString(LIT_NEG_LONG))
  println(toString(LIT_BYTE) + " " + toString(LIT_DOUBLE) + " " + toString(LIT_NEG_DOUBLE) + " " + toString(LIT_CHAR))
  println(toString(LIT_BOOL) + " " + LIT_TEXT)
  println(toString(CALLED) + " " + toString(CHAINED) + " " + TEXT)
  val sum: Long = LIT_LONG + LIT_INT.toLong()
  println(toString(sum))
  0
}
