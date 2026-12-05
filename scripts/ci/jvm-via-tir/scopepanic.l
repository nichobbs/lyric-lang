//! scopepanic.l - a `scope` whose body panics while a spawned task is still running, lowered from TIR on the JVM (docs/70 phase 4b,
//! D1128): the panic propagates at once, because the exception path cancels the outstanding tasks (`shutdownNow`) instead of
//! closing the executor, which waits for them (#5569).
package Fixtures.ScopePanicViaTir

import Std.Core
import Std.Console as Console
import Std.Time

protected type GoFlag {
  var v: Int = 0
  entry raise() {
    v = 1
  }
  entry get(): Int {
    return v
  }
}

func loiter(go: in GoFlag): Int {
  var waited = 0
  while go.get() == 0 and waited < 20 {
    sleepMillis(50)
    waited = waited + 1
  }
  while go.get() == 1 {
    sleepMillis(200)
  }
  0
}

func panicWithUnfinishedSpawn(): Unit {
  val go = GoFlag()
  scope {
    val t = spawn loiter(go)
    go.raise()
    panic("boom-in-scope-body")
  }
}

func main(): Int {
  var msg = "no panic"
  try {
    panicWithUnfinishedSpawn()
  } catch Bug as e {
    msg = e.message
  }
  Console.println(msg)
  0
}
