//! externprimarrays.l - `impl` members of a host interface whose parameters are primitive arrays other than `byte[]`, lowered from TIR on the
//! JVM (docs/70 phase 4b part 23, D1435): the host's `int[]`, `long[]`, `double[]`, `float[]`, `boolean[]` and `char[]` are read as the boxed
//! slice a Lyric `slice[T]` is, converted once on entry.  The AST lowering declares the slots as `Object[]` and fails to
//! verify any member that reads the elements, so this fixture is checked against the output it is specified to print, not against the AST build.
package ExternPrimArraysViaTir

import Std.Core
import Std.Console as Console

extern type Sink = "fx.Sink"

@externStatic
@externTarget("fx.Feeder.feed")
func feed(s: in Sink): Unit = ()

ref record Acc {
  var ints: Int
  var longs: Long
  var doubles: Double
  var floats: Float
  var trues: Int
  var chars: String
}

impl Sink for Acc {
  func putInts(a: in slice[Int]): Unit {
    for x in a {
      self.ints = self.ints + x
    }
  }

  func putLongs(a: in slice[Long]): Unit {
    for x in a {
      self.longs = self.longs + x
    }
  }

  func putDoubles(a: in slice[Double]): Unit {
    for x in a {
      self.doubles = self.doubles + x
    }
  }

  func putFloats(a: in slice[Float]): Unit {
    for x in a {
      self.floats = self.floats + x
    }
  }

  func putBools(a: in slice[Bool]): Unit {
    for x in a {
      if x {
        self.trues = self.trues + 1
      }
    }
  }

  func putChars(a: in slice[Char]): Unit {
    for x in a {
      self.chars = self.chars + toString(x)
    }
  }

  func report(): String {
    toString(self.ints) + " " + toString(self.longs) + " " + toString(self.doubles) + " " + toString(self.floats) + " " +
      toString(self.trues) +
      " " +
      self.chars
  }
}

func main(): Unit {
  val a = Acc(ints = 0, longs = 0.toLong(), doubles = 0.0, floats = 0.0.toFloat(), trues = 0, chars = "")
  feed(a)
  Console.println(a.report())
}
