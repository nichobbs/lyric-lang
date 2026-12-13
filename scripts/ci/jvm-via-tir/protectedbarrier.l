//! protectedbarrier.l - the members of a protected type with a `when:` barrier, lowered from TIR on the JVM (docs/70 phase 4b part 21, D1398):
//! the member is `synchronized`, waits on its barrier after its entry checks (`while not barrier { this.wait() }`) and wakes the waiters of the
//! type's barriers on every way out.  A consumer spawned before the producer fills the slot blocks until `put` wakes it.
package ProtectedBarrierViaTir

import Std.Core
import Std.Console as Console

protected type Slot {
  var full: Bool = false
  var item: Int = 0

  entry put(x: in Int): Unit
    when: not full
  {
    item = x
    full = true
  }

  entry take(): Int
    when: full
  {
    full = false
    item
  }

  func peek(): Int {
    item
  }
}

async func consume(s: in Slot): Int {
  s.take()
}

func main(): Unit {
  val s = Slot()
  s.put(4)
  Console.println(toString(s.take()))
  scope {
    val t = spawn consume(s)
    s.put(9)
    Console.println(toString(await t))
  }
  s.put(1)
  Console.println(toString(s.peek()))
}
