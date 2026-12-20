//! hostbytes.l - host calls that take and return a `byte[]`, lowered from TIR on the JVM (docs/70 phase 4b, D1116): a `slice[Byte]` argument
//! is copied into the `byte[]` the host method names and a `byte[]` result is boxed into the `slice[Byte]` the Lyric type is.
package Fixtures.HostBytesViaTir

import Std.Core
import Std.Console as Console
import Std.Collections

extern type JBAOS = "java.io.ByteArrayOutputStream"

extern type JBAIS = "java.io.ByteArrayInputStream"

extern type JDIS = "java.io.DataInputStream"

func collect(a: in slice[Byte], b: in slice[Byte]): slice[Byte] {
  val acc: JBAOS = JBAOS.new()
  acc.write(a)
  acc.write(b)
  acc.toByteArray()
}

func total(bytes: in slice[Byte]): Int {
  var t = bytes.length * 1000
  for x in bytes {
    t = t + x.toInt()
  }
  t
}

func through(bytes: in slice[Byte]): Int {
  val src = JBAIS.new(bytes)
  src.available()
}

func nested(bytes: in slice[Byte]): Int {
  val d = JDIS.new(JBAIS.new(bytes))
  d.available()
}

func window(bytes: in slice[Byte]): Int {
  val acc: JBAOS = JBAOS.new()
  acc.write(bytes, 1, 2)
  acc.size()
}

func main(): Int {
  val a = stringToUtf8Bytes("hé")
  val b = stringToUtf8Bytes("!")
  val joined = collect(a, b)
  Console.println(toString(total(joined)))
  Console.println(toString(through(joined)))
  Console.println(toString(total(a)))
  Console.println(toString(nested(joined)))
  Console.println(toString(window(joined)))
  0
}
