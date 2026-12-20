//! hostlambda.l - a lambda passed to a host functional interface, lowered from TIR on the JVM (docs/70 phase 4b, D1126): the host
//! gets an adapter class that implements the interface (`Runnable`, `Function`, `Comparator`) and calls the lambda.
package Fixtures.HostLambdaViaTir

import Std.Core
import Std.Console as Console
import Std.Collections

extern type Thread = "java.lang.Thread"

extern type JOptional = "java.util.Optional"

func runThread(): Int {
  var hits = 0
  val t = Thread.new({ -> hits = hits + 7 })
  t.start()
  t.join()
  hits
}

func later(msg: in String): String {
  val t = Thread.new({ -> Console.println(msg) })
  t.start()
  t.join()
  "ran"
}

// A `Comparator` returns an `int` (the adapter boxes it) and a `Function` takes and returns a reference: the adapter adapts the result.
func sortDesc(): String {
  val xs: List[Int] = newList()
  xs.add(3)
  xs.add(1)
  xs.add(2)
  xs.sort({ a: Int, b: Int -> b - a })
  toString(xs[0]) + toString(xs[1]) + toString(xs[2])
}

func mapped(): String {
  val o = JOptional.of("abc")
  val m = o.map({ s: String -> s + "!" })
  m.get()
}

func main(): Int {
  Console.println(toString(runThread()))
  Console.println(toString(runThread() * 5))
  Console.println(later("ran"))
  Console.println(sortDesc())
  Console.println(mapped())
  0
}
