//! app.l - the entry package of the two-package fixture of `jvm-via-tir-project-e2e.sh` (docs/70 phase 4b, D990): calls into
//! another project package, instances of the standard library's generic `unwrapOr` at `Int` and at the library's record, and a private generic named as one of the library's (D1153).
package XApp

import Std.Core
import Std.Console as Console
import XLib

func pick(o: in Option[Pt]): Pt {
  unwrapOr(o, origin())
}

func twice[T](a: in T, b: in T): T {
  a
}

/// Named as the library's block, with a field of another type.
config Knobs {
  size: Int = 7
}

record Plain {
  n: Int
}

impl Sink for Plain {
  func put(v: in Int): Int {
    v * 3
  }
}

func runSink(s: in Sink, k: in Int): Int {
  s.put(k)
}

wire Main {
  singleton box: Box = Box(n = bonus())
  expose box
}

func main(): Unit {
  Console.println(toString(twice(8, 9)))
  Console.println(toString(libTwice(6)))
  Console.println(toString(plain(1)))
  Console.println(toString(sum(Pt(x = 3, y = 4))))
  Console.println(toString(unwrapOr(Some(value = 5), 9)))
  Console.println(toString(sum(pick(Some(value = Pt(x = 7, y = 8))))))
  Console.println(toString(sum(pick(None))))
  Console.println(toString(choose(3, 4, false)))
  Console.println(toString(sum(choose(Pt(x = 1, y = 2), Pt(x = 5, y = 6), false))))
  Console.println(toString(encodedLength("abc")))
  Console.println(toString(recovered().length))
  match names(true) {
    case Ok(xs) -> Console.println(toString(xs.length))
    case Err(e) -> Console.println(e)
  }
  Console.println(toString(runSink(Plain(n = 1), SINKARG)))
  Console.println(toString(Knobs.size))
  Console.println(libKnob())
  Main.bootstrap()
  Console.println(toString(Main.box().n))
}
