//! finals.l - `try`/`finally` and `defer` lowered from TIR on the JVM (docs/70 phase 4b, D994): the finalizer runs on the
//! fall-off, before a `return`, `break` or `continue` that leaves its region, and when an exception passes through.
package FinalsViaTirJvm

import Std.Core
import Std.Collections
import Std.Console as Console

func fallOff(log: in List[String]): Int {
  try {
    log.add("body")
  } finally {
    log.add("fin")
  }
  1
}

func early(n: in Int, log: in List[String]): Int {
  try {
    if n > 0 {
      return 10
    }
    log.add("late")
  } finally {
    log.add("fin")
  }
  20
}

func inLoop(log: in List[String]): Int {
  var i = 0
  var hits = 0
  while i < 5 {
    i = i + 1
    try {
      if i == 2 {
        continue
      }
      if i == 4 {
        break
      }
      hits = hits + 1
    } finally {
      log.add("f" + toString(i))
    }
  }
  hits
}

func thrower(log: in List[String]): Int {
  try {
    panic("boom")
  } finally {
    log.add("fin")
  }
  0
}

func catcher(log: in List[String]): Int {
  var r = 0
  try {
    r = thrower(log)
  } catch Bug {
    r = -1
    log.add("caught")
  }
  r
}

func nested(log: in List[String]): Int {
  try {
    try {
      return 1
    } finally {
      log.add("inner")
    }
  } finally {
    log.add("outer")
  }
  2
}

func deferred(log: in List[String]): Int {
  defer {
    log.add("deferred")
  }
  log.add("work")
  7
}

func deferredEarly(n: in Int, log: in List[String]): Int {
  defer {
    log.add("d1")
  }
  if n > 0 {
    return 3
  }
  log.add("rest")
  4
}

func endsInReturn(n: in Int, log: in List[String]): Int {
  defer {
    log.add("d")
  }
  val x = match n { case 0 -> 5; case _ -> return 9 }
  return x + 1
}

func dump(log: in List[String]): String {
  var s = ""
  for x in log {
    s = s + x + ","
  }
  s
}

func main(): Int {
  val a: List[String] = newList()
  Console.println(toString(fallOff(a)) + " " + dump(a))
  val b: List[String] = newList()
  Console.println(toString(early(1, b)) + " " + dump(b))
  val b2: List[String] = newList()
  Console.println(toString(early(0, b2)) + " " + dump(b2))
  val c: List[String] = newList()
  Console.println(toString(inLoop(c)) + " " + dump(c))
  val d: List[String] = newList()
  Console.println(toString(catcher(d)) + " " + dump(d))
  val e: List[String] = newList()
  Console.println(toString(nested(e)) + " " + dump(e))
  val f: List[String] = newList()
  Console.println(toString(deferred(f)) + " " + dump(f))
  val g: List[String] = newList()
  Console.println(toString(deferredEarly(1, g)) + " " + dump(g))
  val h: List[String] = newList()
  Console.println(toString(deferredEarly(0, h)) + " " + dump(h))
  val k: List[String] = newList()
  Console.println(toString(endsInReturn(0, k)) + toString(endsInReturn(1, k)) + " " + dump(k))
  0
}
