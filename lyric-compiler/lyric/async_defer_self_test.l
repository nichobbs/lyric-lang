//! async_defer_self_test.l - `await` inside a `defer` block of an `async func` (#9502).
//!
//! `defer D` runs `D` when the function exits, whether it falls off the end or returns early, and an `await` in `D`
//! suspends like any other.  The cases are the language's, so every backend (and the TIR port of the MSIL backend)
//! must give these answers.
//!
//!   lyric test lyric-compiler/lyric/async_defer_self_test.l
@test_module
package Lyric.AsyncDeferSelfTest

import Std.Core
import Std.Task
import Std.Testing
import Std.Collections

async func tick(n: in Int): Int {
  n
}

async func deferAwaitsAtEnd(log: in List[Int]): Int {
  defer {
    val n = await tick(7)
    log.add(n)
  }
  val m = await tick(3)
  log.add(m)
  m + 1
}

async func deferAwaitsOnEarlyReturn(log: in List[Int]): Int {
  defer {
    val n = await tick(7)
    log.add(n)
  }
  val m = await tick(3)
  if m > 0 {
    log.add(m)
    return m + 1
  }
  0
}

async func twoDefersRunLastFirst(log: in List[Int]): Int {
  defer {
    val a = await tick(1)
    log.add(a)
  }
  defer {
    val b = await tick(2)
    log.add(b)
  }
  val m = await tick(3)
  log.add(m)
  m
}

test "an await in a defer block runs after the body, at the end of the function" {
  val log: List[Int] = newList()
  val r = await deferAwaitsAtEnd(log)
  assertEqualInt(r, 4, "result")
  assertEqualInt(log.count, 2, "two entries")
  assertEqualInt(log[0], 3, "the body first")
  assertEqualInt(log[1], 7, "the deferred await last")
}

test "an await in a defer block runs on an early return" {
  val log: List[Int] = newList()
  val r = await deferAwaitsOnEarlyReturn(log)
  assertEqualInt(r, 4, "result")
  assertEqualInt(log.count, 2, "two entries")
  assertEqualInt(log[0], 3, "the body first")
  assertEqualInt(log[1], 7, "the deferred await last")
}

test "defer blocks that await run last-declared first" {
  val log: List[Int] = newList()
  val r = await twoDefersRunLastFirst(log)
  assertEqualInt(r, 3, "result")
  assertEqualInt(log.count, 3, "three entries")
  assertEqualInt(log[0], 3, "the body")
  assertEqualInt(log[1], 2, "the later defer")
  assertEqualInt(log[2], 1, "the earlier defer")
}
