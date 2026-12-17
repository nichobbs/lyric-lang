//! uncalledinout.l - functions that declare `out` and `inout` parameters of several kinds and that nothing in the program calls (#10138): the jar must
//! still start.  The method descriptors name the `Lyric$Ref$<K>` place-reference interfaces, which the package used to emit only when a call site passed a
//! place, so a library function with an `inout` parameter its own program never called made a jar the JVM refused to load
//! (`NoClassDefFoundError: Lyric/Lyric$Ref$I`).
package Fixtures.UncalledInoutViaTir

import Std.Core
import Std.Console as Console

func bumpInt(x: inout Int, n: in Int): Unit {
  x += n
}

func bumpLong(x: inout Long, n: in Long): Unit {
  x += n
}

func scale(x: inout Double, k: in Double): Unit {
  x = x * k
}

func tag(s: inout String): Unit {
  s = s + "!"
}

func flip(b: inout Bool): Unit {
  b = not b
}

func main(): Int {
  Console.println("started")
  0
}
