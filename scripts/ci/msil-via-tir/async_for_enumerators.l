//! async_for_enumerators.l - a `for` over an async generator or a host collection whose body suspends, inside an `async func`, lowers from TIR:
//! the enumerator and the unwinding flag are saved in state-machine fields like any local read after a suspension (docs/70 phase 4c part 25, D1439).
package AsyncForEnumeratorsViaTirMsil

import Std.Collections
import Std.Task

async func pause(): Unit {
  await Std.Task.delay(5);
  ()
}

async func genUpTo(n: in Int): Int {
  var i = 1
  while i <= n {
    yield i
    i = i + 1
  }
}

async func genGuarded(log: in List[String]): Int {
  try {
    yield 1
    yield 2
    yield 3
  } finally {
    log.add("gen finally")
  }
}

async func sumGenerator(): Int {
  var t = 0
  for x in genUpTo(4) {
    await pause()
    t = t + x
  }
  t
}

async func sumSetElements(): Int {
  val s: Set[Int] = newSet()
  s.add(10)
  s.add(20)
  s.add(30)
  var t = 0
  for x in s {
    await pause()
    t = t + x
  }
  t
}

async func breakOutOfGuarded(log: in List[String]): Int {
  var t = 0
  for x in genGuarded(log) {
    await pause()
    log.add("got ${x}")
    t = t + x
    if x == 2 {
      break
    }
  }
  log.add("after loop")
  t
}

func main(): Int {
  println(toString(await sumGenerator()))
  println(toString(await sumSetElements()))
  val log: List[String] = newList()
  println(toString(await breakOutOfGuarded(log)))
  for line in log {
    println(line)
  }
  0
}
