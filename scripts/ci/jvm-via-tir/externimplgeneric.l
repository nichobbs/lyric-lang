//! externimplgeneric.l - a member of an `impl` of an extern interface that calls a generic function, lowered from TIR on the JVM
//! (docs/70 phase 4b part 21, D1407): the member's descriptor comes from the host interface's metadata and its body calls an instance of
//! `ident` that has no AST copy once the AST monomorphiser is skipped, so the typed IR must take the member (`Std.TlsClientContext`'s
//! `AllTrustingHandler.invoke` is the same shape).
package ExternImplGenericViaTir

import Std.Core
import Std.Console as Console

extern type JRunnable = "java.lang.Runnable"

func ident[T](x: in T): T = x

ref record Job {
  var runs: Int
}

impl JRunnable for Job {
  func run(): Unit {
    self.runs = ident(self.runs) + 1
    Console.println(ident("ran"))
  }
}

func main(): Unit {
  val j = Job(runs = 0)
  j.run()
  j.run()
  Console.println(toString(j.runs))
}
