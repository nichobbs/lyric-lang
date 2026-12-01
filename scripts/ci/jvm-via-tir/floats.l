//! floats.l - `toString` of `Double` lowered from TIR on the JVM (docs/70 phase 4b, D985): the text is .NET's, not Java's
//! (a whole value has no ".0", a large one is "1E+20"), through the package helper `__lyricDStr`.
package FloatsViaTirJvm

import Std.Core
import Std.Console as Console

func show(x: in Double): String {
  toString(x)
}

func area(r: in Double): Double {
  r * r * 3.0
}

func main(): Unit {
  Console.println(show(1500.0))
  Console.println(show(0.5))
  Console.println(show(0.1 + 0.2))
  Console.println(show(-2.5))
  Console.println(show(area(10.0)))
  Console.println("v=" + show(1.0e20))
}
