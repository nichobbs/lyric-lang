//! `buffer[T]` over every scalar element type (D1523): the JVM keeps a buffer of a scalar in the primitive array an `array[N, T]` of it
//! would use, so a read or a write of an element never boxes; every other element type keeps its list of boxed elements.  The behaviour
//! is the same on every target.  Each element type is read, written (compound writes where the type has an operator), shared and written
//! through both handles, iterated, taken as a slice and passed through a generic function and a generic record's erased member (whose
//! element type the JVM does not know, so it reads either storage).
//!
//!   lyric test --target dotnet lyric-compiler/lyric/buffer_elems_self_test.l
//!   lyric test --target jvm    lyric-compiler/lyric/buffer_elems_self_test.l
//!   lyric test --target native lyric-compiler/lyric/buffer_elems_self_test.l
@test_module
package Lyric.BufferElemsSelfTest

import Std.Core
import Std.Collections
import Std.Testing
import Std.Buffer

ref record Holder[T] where T: Plain {
  var items: buffer[T]
}

func holderOf[T](n: in Int, v: in T): Holder[T]
  where T: Plain
{
  Holder(items = filled(n, v))
}

func (h: in Holder[T]) count[T](): Int
  where T: Plain
{
  h.items.length
}

func (h: in Holder[T]) at[T](i: in Int): T
  where T: Plain
{
  h.items[i]
}

func (h: inout Holder[T]) put[T](i: in Int, v: in T)
  where T: Plain
{
  h.items[i] = v
}

func (h: in Holder[T]) snapshot[T](): buffer[T]
  where T: Plain
{
  h.items
}

func (h: in Holder[T]) asSlice[T](): slice[T]
  where T: Plain
{
  toSlice(h.items)
}

func (h: in Holder[T]) countEqual[T](v: in T): Int
  where T: Plain
{
  var n = 0
  for x in h.items {
    if x == v {
      n = n + 1
    }
  }
  n
}

func fresh[T](n: in Int, v: in T): buffer[T]
  where T: Plain
{
  filled(n, v)
}

test "Int elements: read, write, compound write, length" {
  var b = filled(4, 7)
  b[1] = 20
  b[2] += 5
  b[3] *= 3
  assertEqualInt(b.length, 4, "length")
  assertEqualInt(b[0], 7, "untouched")
  assertEqualInt(b[1], 20, "assigned")
  assertEqualInt(b[2], 12, "compound add")
  assertEqualInt(b[3], 21, "compound mul")
}

test "Int elements: a write through the second handle of a shared buffer does not reach the first" {
  var a = filled(3, 1)
  var b = a
  b[0] = 50
  assertEqualInt(a[0], 1, "first handle")
  assertEqualInt(b[0], 50, "second handle")
  a[1] = 60
  assertEqualInt(a[1], 60, "first handle written after")
  assertEqualInt(b[1], 1, "second handle not reached")
  var c = a
  a[2] = 70
  c[2] = 80
  assertEqualInt(a[2], 70, "a written through both handles")
  assertEqualInt(c[2], 80, "c written through both handles")
  assertEqualInt(b[2], 1, "b still the original")
}

test "Long elements: values above 32 bits survive a write, a share and a slice" {
  var b = filled(3, 3000000000i64)
  b[1] = 9000000000i64
  b[2] += 1i64
  var c = b
  c[0] = -5i64
  assertTrue(b[0] == 3000000000i64, "b[0]")
  assertTrue(b[1] == 9000000000i64, "b[1]")
  assertTrue(b[2] == 3000000001i64, "b[2]")
  assertTrue(c[0] == -5i64, "c[0]")
  assertTrue(c[1] == 9000000000i64, "c[1] shared")
  val s = toSlice(b)
  assertEqualInt(s.length, 3, "slice length")
  assertTrue(s[1] == 9000000000i64, "slice element")
}

test "Double and Float elements" {
  var d = filled(3, 1.5)
  d[1] = 2.25
  d[2] += 0.5
  assertTrue(d[0] == 1.5 and d[1] == 2.25 and d[2] == 2.0, "Double values")
  var e = d
  e[0] = -1.0
  assertTrue(d[0] == 1.5 and e[0] == -1.0, "Double copy on write")
  var f = filled(3, 1.5f32)
  f[1] = 2.25f32
  f[2] *= 2.0f32
  assertTrue(f[0] == 1.5f32 and f[1] == 2.25f32 and f[2] == 3.0f32, "Float values")
  var g = f
  g[2] = 9.0f32
  assertTrue(f[2] == 3.0f32 and g[2] == 9.0f32, "Float copy on write")
}

test "Bool and Char elements" {
  var flags = filled(3, false)
  flags[1] = true
  assertTrue(not flags[0] and flags[1] and not flags[2], "Bool values")
  var more = flags
  more[0] = true
  assertTrue(not flags[0] and more[0], "Bool copy on write")
  var cs = filled(3, 'a')
  cs[2] = 'z'
  assertTrue(cs[0] == 'a' and cs[1] == 'a' and cs[2] == 'z', "Char values")
  var ds = cs
  ds[0] = 'q'
  assertTrue(cs[0] == 'a' and ds[0] == 'q', "Char copy on write")
  var seen = 0
  for c in cs {
    if c == 'a' {
      seen = seen + 1
    }
  }
  assertEqualInt(seen, 2, "iterated Chars")
}

test "Byte elements keep their unsigned value" {
  var b = filled(3, 200u8)
  b[1] = 255u8
  b[2] = 7u8
  assertEqualInt(b[0].toInt(), 200, "200")
  assertEqualInt(b[1].toInt(), 255, "255")
  assertEqualInt(b[2].toInt(), 7, "7")
  var c = b
  c[0] = 1u8
  assertEqualInt(b[0].toInt(), 200, "original")
  assertEqualInt(c[0].toInt(), 1, "copy")
  val s = toSlice(b)
  assertEqualInt(s.length, 3, "slice length")
  assertEqualInt(s[0].toInt(), 200, "slice 200")
  assertEqualInt(s[1].toInt(), 255, "slice 255")
  var total = 0
  for x in b {
    total = total + x.toInt()
  }
  assertEqualInt(total, 462, "iterated bytes")
}

test "a slice of a Byte buffer is a copy" {
  var b = filled(2, 9u8)
  val s = toSlice(b)
  b[0] = 1u8
  assertEqualInt(s[0].toInt(), 9, "slice not changed by a later write")
  assertEqualInt(b[0].toInt(), 1, "buffer written")
}

test "UInt and ULong elements keep their unsigned value" {
  var u = filled(3, 4000000000u32)
  u[1] = 10u32
  u[2] += 5u32
  assertEqualString(toString(u[0]), "4000000000", "UInt above 2^31")
  assertEqualString(toString(u[1]), "10", "UInt 10")
  assertEqualString(toString(u[2]), "4000000005", "UInt compound")
  var v = u
  v[0] = 1u32
  assertEqualString(toString(u[0]), "4000000000", "UInt original")
  var w = filled(2, 18446744073709551615u64)
  w[1] = 3u64
  assertEqualString(toString(w[0]), "18446744073709551615", "ULong max")
  assertEqualString(toString(w[1]), "3", "ULong 3")
  var x = w
  x[1] = 4u64
  assertEqualString(toString(w[1]), "3", "ULong original")
  assertEqualString(toString(x[1]), "4", "ULong copy")
}

test "a generic function over buffer[T] builds and reads every element type" {
  val a = fresh(2, 5)
  val b = fresh(2, 5i64)
  val c = fresh(2, 2.5)
  val d = fresh(2, true)
  val e = fresh(2, 'x')
  val f = fresh(2, 200u8)
  val g = fresh(2, 4000000000u32)
  assertEqualInt(a[1], 5, "Int")
  assertTrue(b[1] == 5i64, "Long")
  assertTrue(c[1] == 2.5, "Double")
  assertTrue(d[1], "Bool")
  assertTrue(e[1] == 'x', "Char")
  assertEqualInt(f[1].toInt(), 200, "Byte")
  assertEqualString(toString(g[1]), "4000000000", "UInt")
}

test "a generic record's member reads and writes a buffer of every element type" {
  var a = holderOf(3, 5)
  a.put(1, 9)
  assertEqualInt(a.count(), 3, "Int count")
  assertEqualInt(a.at(0), 5, "Int at")
  assertEqualInt(a.at(1), 9, "Int put")
  assertEqualInt(a.countEqual(5), 2, "Int for loop")
  var b = holderOf(2, 3000000000i64)
  b.put(0, 1i64)
  assertTrue(b.at(0) == 1i64 and b.at(1) == 3000000000i64, "Long")
  var c = holderOf(2, 200u8)
  c.put(1, 255u8)
  assertEqualInt(c.at(0).toInt(), 200, "Byte 200")
  assertEqualInt(c.at(1).toInt(), 255, "Byte 255")
  var d = holderOf(2, 4000000000u32)
  d.put(1, 7u32)
  assertEqualString(toString(d.at(0)), "4000000000", "UInt")
  assertEqualString(toString(d.at(1)), "7", "UInt put")
  var e = holderOf(2, 'a')
  e.put(1, 'b')
  assertTrue(e.at(0) == 'a' and e.at(1) == 'b', "Char")
  var f = holderOf(2, 1.5)
  f.put(0, 4.5)
  assertTrue(f.at(0) == 4.5 and f.at(1) == 1.5, "Double")
  var g = holderOf(2, true)
  g.put(0, false)
  assertTrue(not g.at(0) and g.at(1), "Bool")
}

test "a snapshot taken from an erased member shares and then copies" {
  var h = holderOf(3, 10)
  val snap = h.snapshot()
  h.put(0, 99)
  assertEqualInt(snap[0], 10, "snapshot")
  assertEqualInt(h.at(0), 99, "holder")
  var viaSnap = snap
  viaSnap[1] = 55
  assertEqualInt(h.at(1), 10, "holder not reached")
  assertEqualInt(viaSnap[1], 55, "snapshot copy")
  assertEqualInt(snap[1], 10, "snapshot original")
}

test "a slice taken from an erased member holds the elements" {
  val h = holderOf(3, 6)
  val s = h.asSlice()
  assertEqualInt(s.length, 3, "length")
  assertEqualInt(s[2], 6, "element")
  val hb = holderOf(2, 200u8)
  val sb = hb.asSlice()
  assertEqualInt(sb[1].toInt(), 200, "Byte element")
}

test "a buffer is captured by a closure as a value" {
  var b = filled(3, 1)
  val read = { i: Int -> b[i] }
  b[0] = 100
  assertEqualInt(read(0), 1, "closure sees the value at capture")
  assertEqualInt(b[0], 100, "buffer written")
}

test "a buffer of records keeps its boxed storage" {
  var rs = filled(2, Pair(a = 1, b = 2))
  rs[0] = Pair(a = 3, b = 4)
  var other = rs
  other[1] = Pair(a = 5, b = 6)
  assertEqualInt(rs[0].a, 3, "first")
  assertEqualInt(rs[1].a, 1, "second original")
  assertEqualInt(other[1].a, 5, "second copy")
}

record Pair {
  a: Int
  b: Int
}
