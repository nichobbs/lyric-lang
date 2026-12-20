//! externbytesread.l - an `impl` of a host interface whose method takes a `slice[Byte]` (the host's `byte[]`), called from Lyric,
//! lowered from TIR on the JVM (docs/70 phase 4b part 15, D1301): the slice crosses the host boundary as the `byte[]` the
//! interface method declares.
package ExternBytesReadViaTir

import Std.Core
import Std.Console as Console

extern type JChecksum = "java.util.zip.Checksum"

ref record Counter {
  var sum: Int
}

impl JChecksum for Counter {
  func update(b: in slice[Byte], off: Int, len: Int): Unit {
    self.sum = self.sum + b.length + b[off].toInt()
  }

  func update(b: Int): Unit {
    self.sum = self.sum + 1
  }

  func getValue(): Long {
    self.sum.toLong()
  }

  func reset(): Unit {
    self.sum = 0
  }
}

func feed(c: in Counter, data: in slice[Byte]): Unit {
  c.update(data, 0, data.length)
}

func main(): Unit {
  val c = Counter(sum = 0)
  val data: slice[Byte] = [10.toByte(), 20.toByte(), 30.toByte(), 40.toByte()]
  feed(c, data)
  c.update(7)
  Console.println(toString(c.getValue()))
}
