//! bytes.l - a `Byte` in a boxed or erased slot and `slice[Byte]` lowered from TIR on the JVM (docs/70 phase 4b, D1024): a `Byte` is the unsigned 0..255 in
//! an int, boxed as the signed `java.lang.Byte` and masked when unboxed, so values of 128 and above round-trip through a slice, an `Option` payload, a
//! `List` and a record field.  `jvm-via-tir-e2e.sh` runs it both ways.
package BytesViaTirJvm

import Std.Core
import Std.Collections
import Std.Console as Console

record Pack {
  b: Byte
}

func throughSlice(): Int {
  val xs: slice[Byte] = [200u8, 5u8, 255u8]
  var t = 0
  for b in xs {
    t = t + b.toInt()
  }
  t + xs[0].toInt() * 1000
}

func sliceCompare(): Bool {
  val xs: slice[Byte] = [200u8, 7u8]
  xs[0] == 200u8 and xs[0] > xs[1]
}

func grown(): Int {
  val xs: slice[Byte] = [1u8]
  val ys = xs.append(129u8).concat([250u8])
  ys.length * 1000 + ys[1].toInt() + ys[2].toInt()
}

func throughOption(): Int {
  val o: Option[Byte] = Some(value = 200u8)
  match o {
    case Some(v) -> v.toInt() + (if v > 100u8 { 1000 } else { 0 })
    case None -> 0
  }
}

func throughList(): Int {
  val l: List[Byte] = newList()
  l.add(250u8)
  l.add(3u8)
  l[0].toInt() + l[1].toInt() + (if l[0] > l[1] { 1000 } else { 0 })
}

func throughRecord(): Int {
  val p = Pack(b = 255u8)
  p.b.toInt() + (if p.b == 255u8 { 1000 } else { 0 })
}

func makeByte(n: in Int): Byte {
  n.toByte()
}

func throughCall(): Int {
  val b = makeByte(300)
  val c = makeByte(200)
  b.toInt() * 1000 + c.toInt() + (if c > b then 10000 else 0)
}

func utf8Total(s: in String): Int {
  val b = stringToUtf8Bytes(s)
  var t = b.length * 1000
  for x in b {
    t = t + x.toInt()
  }
  t
}

val TOP: Byte = 255u8

func throughStatic(): Int {
  TOP.toInt() + (if TOP == 255u8 { 1000 } else { 0 })
}

func throughCell(): Int {
  var b: Byte = 200u8
  val f = { -> b.toInt() }
  b = 250u8
  f() + b.toInt()
}

func main(): Int {
  Console.println(toString(throughSlice()))
  Console.println(toString(sliceCompare()))
  Console.println(toString(grown()))
  Console.println(toString(throughOption()))
  Console.println(toString(throughList()))
  Console.println(toString(throughRecord()))
  Console.println(toString(throughCall()))
  Console.println(toString(utf8Total("h\u{e9}")))
  Console.println(toString(throughStatic()))
  Console.println(toString(throughCell()))
  0
}
