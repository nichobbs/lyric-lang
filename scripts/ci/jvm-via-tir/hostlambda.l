//! hostlambda.l - a lambda passed to a host functional interface, lowered from TIR on the JVM (docs/70 phase 4b, D1118): the host
//! gets an adapter class that implements the interface (`Runnable`, `Function`) and calls the lambda.
package Fixtures.HostLambdaViaTir

import Std.Core
import Std.Console as Console

extern type Thread = "java.lang.Thread"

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

func main(): Int {
  Console.println(toString(runThread()))
  Console.println(toString(runThread() * 5))
  Console.println(later("ran"))
  0
}
