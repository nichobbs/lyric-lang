//! bytes.l - `Byte` values, `slice[Byte]` and `List[Byte]` lowered from TIR on dotnet (docs/70 phase 4c, D976):
//! a literal, a parameter and result, a slice literal read by index and by `for`, a `List` of bytes and a slice of strings;
//! `msil-via-tir-e2e.sh` runs it both ways.
package BytesViaTirMsil

import Std.Core
import Std.Collections

func firstByte(xs: in slice[Byte]): Byte {
  xs[0]
}

func sumBytes(xs: in slice[Byte]): Int {
  var total = 0
  for b in xs {
    total = total + b.toInt()
  }
  total
}

func pass(b: in Byte): Byte {
  b
}

func lastOf(items: in List[Byte]): Byte {
  items[items.count - 1]
}

func joined(ws: in slice[String]): String {
  var acc = ""
  for w in ws {
    acc = acc + w
  }
  acc
}

func main(): Unit {
  val bs: slice[Byte] = [1, 200, 7]
  println(firstByte(bs).toInt())
  println(sumBytes(bs))
  println(pass(255).toInt())
  println(pass(9).toLong() * 1000000000000)
  val items: List[Byte] = newList()
  items.add(3)
  items.add(250)
  println(lastOf(items).toInt())
  println(joined(["x", "y", "z"]))
}
