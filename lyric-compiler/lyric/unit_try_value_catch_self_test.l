//! unit_try_value_catch_self_test.l - a `try` whose body yields Unit and whose catch arm ends in a call that
//! returns a value (`list.add(..)`) is a Unit statement on both targets (#9069 item 4, D1064).  The JVM
//! backend used to reject it with `J004`.
@test_module
package Lyric.UnitTryValueCatchSelfTest

import Std.Core
import Std.Collections
import Std.Testing

// A try body that yields Unit with a catch arm ending in `list.add(..)` (a call the JVM lowers
// to one returning `boolean`) is Unit-typed throughout, in a branch, a loop body and a match
// arm alike; it used to be J004 (#9069).
func mayPanicUnit(n: in Int): Unit {
  if n > 1 {
    panic("boom")
  }
}

func unitTryAddsInCatch(n: in Int, log: in List[String]): Unit {
  if n > 0 {
    try {
      mayPanicUnit(n)
    } catch Bug as _ {
      log.add("branch")
    }
  } else {
    log.add("else")
  }
  var i = 0
  while i < 2 {
    try {
      mayPanicUnit(n)
    } catch Bug as _ {
      log.add("loop")
    }
    i = i + 1
  }
  match n {
    case 5 -> try { mayPanicUnit(n) } catch Bug as _ { log.add("match") }
    case _ -> ()
  }
}

test "a Unit try body with a value-yielding catch arm compiles and runs (#9069)" {
  val log: List[String] = newList()
  unitTryAddsInCatch(5, log)
  assertEqualInt(log.count, 4, "branch, two loop iterations and the match arm each caught once")
  val quiet: List[String] = newList()
  unitTryAddsInCatch(0, quiet)
  assertEqualInt(quiet.count, 1, "no panic: only the else branch added")
}
