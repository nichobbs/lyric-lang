//! hostcalls.l - calls of methods and constructors of host classes lowered from TIR on the JVM (docs/70 phase 4b, D988):
//! the overload is the one the class's metadata gives for the argument types, as the code generator's auto-FFI resolves it.
package HostCallsViaTirJvm

import Std.Core
import Std.Console as Console

extern type Math = "java.lang.Math"
extern type StringBuilder = "java.lang.StringBuilder"

func biggest(a: in Int, b: in Int): Int {
  Math.max(a, b)
}

func widest(a: in Long, b: in Long): Long {
  Math.max(a, b)
}

func joined(n: in Int): String {
  val sb = StringBuilder.new()
  sb.append("a")
  sb.append(n)
  sb.append(true)
  sb.toString()
}

func absLong(x: in Long): Long {
  Math.abs(x)
}

func main(): Unit {
  Console.println(toString(biggest(3, 9)))
  Console.println(toString(widest(10000000000, 5)))
  Console.println(joined(7))
  Console.println(toString(absLong(0 - 12)))
}
