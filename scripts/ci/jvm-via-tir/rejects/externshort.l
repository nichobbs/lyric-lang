//! externshort.l - an `impl` member of a host interface that takes a `short[]` is refused with J015 (docs/70 phase 4b part 23, D1436): Lyric
//! has no element type to read the array with.
package ExternShortRejectViaTir

import Std.Core
import Std.Console as Console

extern type ShortSink = "fx.ShortSink"

record Sink {
  tag: Int
}

impl ShortSink for Sink {
  func putShorts(a: in slice[Int]): Unit {
    ()
  }
}

func main(): Unit {
  Console.println("built")
}
