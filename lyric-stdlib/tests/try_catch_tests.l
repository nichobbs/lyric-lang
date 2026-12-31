//! try_catch_tests.l - `try` / `catch Bug` / `finally` behave the same on every target (D1584): the handler sees
//! what the block assigned, every way out of the block leaves it, and a panic in a handler reaches the enclosing
//! one.
@test_module
package Std.TryCatch.Tests

import Std.Core
import Std.Collections
import Std.Testing
import Std.Task
import Std.Time

func boom(n: in Int): Int {
  if n > 2 {
    panic("boom " + toString(n))
  }
  n
}

func positive(n: in Int): Int
  requires: n > 0
{
  n
}

func guarded(n: in Int): String {
  var seen = "start"
  try {
    seen = "in"
    val v = boom(n)
    seen = seen + " ok " + toString(v)
  } catch Bug as b {
    seen = seen + " caught " + b.message
  } finally {
    seen = seen + " finally"
  }
  seen
}

func loopExits(failAt: in Int): String {
  var log = ""
  var i = 0
  while i < 100 {
    i = i + 1
    try {
      if i == 2 {
        continue
      }
      if i == 6 {
        break
      }
      if i == failAt {
        val _ = boom(i)
      }
      log = log + toString(i)
    } catch Bug as b {
      return log + " " + b.message
    } finally {
      log = log + "."
    }
  }
  log
}

func nested(): String {
  try {
    try {
      val _ = boom(3)
      "unreached"
    } catch Bug as inner {
      val _ = boom(7)
      "inner " + inner.message
    }
  } catch Bug as outer {
    "outer " + outer.message
  }
}

func withDefer(n: in Int): String {
  var log = ""
  try {
    defer {
      log = log + " deferred"
    }
    log = log + "body"
    val _ = boom(n)
  } catch Bug as b {
    log = log + " caught"
  }
  log
}

func checked(n: in Int): Result[Int, String] {
  if n < 0 {
    return Err(error = "negative")
  }
  Ok(value = n)
}

func propagates(n: in Int): Result[Int, String] {
  var total = 0
  try {
    val v = checked(n)?
    total = v + boom(v)
  } catch Bug as b {
    return Err(error = b.message)
  }
  Ok(value = total)
}

func failedContract(): Bool {
  try {
    val _ = positive(0)
    false
  } catch Bug as b {
    true
  }
}

func outOfBounds(): Bool {
  val xs: List[Int] = newList()
  xs.add(1)
  try {
    val _ = xs[4]
    false
  } catch Exception as e {
    true
  }
}

func deep(depth: in Int): Int {
  try {
    if depth == 0 {
      boom(9)
    } else {
      deep(depth - 1)
    }
  } catch Bug as b {
    if depth == 40 {
      -1
    } else {
      panic(b.message)
    }
  }
}

async func inAsync(n: in Int): String {
  guarded(n)
}

func finallyOverHandlerPanic(): String {
  var log = ""
  try {
    try {
      val _ = boom(3)
    } catch Bug as b {
      val _ = boom(7)
    } finally {
      log = log + "finally "
    }
  } catch Bug as outer {
    log = log + outer.message
  }
  log
}

func finallyWithoutCatch(n: in Int): String {
  var log = ""
  try {
    try {
      val _ = boom(n)
      log = log + "body "
    } finally {
      log = log + "finally "
    }
  } catch Bug as outer {
    log = log + outer.message
  }
  log
}

func finallyUnderFinally(): String {
  var log = ""
  try {
    try {
      try {
        val _ = boom(3)
      } finally {
        log = log + "inner "
      }
    } finally {
      try {
        val _ = boom(4)
      } catch Bug as own {
        log = log + "(" + own.message + ") "
      }
      log = log + "outer "
    }
  } catch Bug as b {
    log = log + b.message
  }
  log
}

/// A `try` whose block suspends the task twice, with another task's `try` active in between.
async func suspends(ms: in Int, fail: in Bool): String {
  var log = "start"
  try {
    sleepMillis(ms)
    log = log + " woke"
    sleepMillis(ms)
    if fail {
      val _ = boom(8)
    }
    log = log + " done"
  } catch Bug as b {
    log = log + " caught " + b.message
  } finally {
    sleepMillis(1)
    log = log + " finally"
  }
  log
}

async func suspendsUnderFinally(): String {
  var log = ""
  try {
    try {
      sleepMillis(5)
      val _ = boom(6)
    } finally {
      log = log + "finally "
    }
  } catch Bug as b {
    sleepMillis(1)
    log = log + b.message
  }
  log
}

async func interleaved(): String {
  var both = ""
  scope {
    val a = spawn suspends(10, true)
    val b = spawn suspends(25, false)
    val x = await a
    val y = await b
    both = x + " | " + y
  }
  both
}

test "the handler sees what the block assigned, then finally runs" {
  assertEqual(guarded(1), "in ok 1 finally", "no panic")
  assertEqual(guarded(5), "in caught boom 5 finally", "panic")
}

test "return, break and continue leave the block" {
  assertEqual(loopExits(0), "1..3.4.5..", "continue and break")
  assertEqual(loopExits(3), "1.. boom 3", "return from the handler")
  var k = 0
  while k < 200 {
    assertEqual(loopExits(4), "1..3. boom 4", "repeated")
    k = k + 1
  }
}

test "a panic in a handler reaches the enclosing one" {
  assertEqual(nested(), "outer boom 7", "nested")
  assertEqual(toString(deep(40)), "-1", "through forty frames")
}

test "finally runs when a panic leaves the statement" {
  assertEqual(finallyOverHandlerPanic(), "finally boom 7", "from the handler")
  assertEqual(finallyWithoutCatch(1), "body finally ", "no panic")
  assertEqual(finallyWithoutCatch(5), "finally boom 5", "no catch")
  assertEqual(finallyUnderFinally(), "inner (boom 4) outer boom 3", "nested, with a try inside finally")
}

test "a try block that suspends its task" {
  assertEqual(await interleaved(), "start woke caught boom 8 finally | start woke done finally", "two tasks")
  assertEqual(await suspendsUnderFinally(), "finally boom 6", "panic after a suspension, no catch")
}

test "defer runs on the normal way out" {
  assertEqual(withDefer(1), "body deferred", "normal exit")
}

test "? leaves the block" {
  assertTrue(isErr(propagates(-1)), "early Err")
  assertTrue(isOk(propagates(1)), "Ok")
  assertTrue(isErr(propagates(5)), "panic")
}

test "contract and bounds failures are caught" {
  assertTrue(failedContract(), "requires")
  assertTrue(outOfBounds(), "index")
}

test "try in an async function" {
  assertEqual(await inAsync(5), "in caught boom 5 finally", "async")
}

test "a panic inside runWithin reaches the caller's catch" {
  var caught = ""
  try {
    val _ = runWithin(5000, { -> boom(9) })
  } catch Bug as b {
    caught = "caught"
  }
  assertEqual(caught, "caught", "raised again on the caller")
}
