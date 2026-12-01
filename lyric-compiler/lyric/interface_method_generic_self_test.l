//! Interface methods with type parameters of their own (#7791 item 2).
//!
//! The conformance check puts the interface method's type parameters in scope
//! on both sides (an impl may rename them), and the JVM erases them in the
//! abstract method's descriptor instead of naming a class `U`.
//!
//!   lyric test --target dotnet lyric-compiler/lyric/interface_method_generic_self_test.l
//!   lyric test --target jvm    lyric-compiler/lyric/interface_method_generic_self_test.l
//!
//! Generic interface methods are not lowered on `--target native` (N0007).
@test_module
package Lyric.InterfaceMethodGenericSelfTest

import Std.Core
import Std.Testing

interface Echo {
  func id[U](self: in Self, x: in U): U
}

record R {
  n: Int
}

impl Echo for R {
  func id[V](self: in R, x: in V): V = x
}

test "an interface method generic over its own type parameter runs on both Int and String" {
  val e: Echo = R(n = 1)
  assertEqualInt(e.id(5), 5, "Int")
  assertEqual(e.id("s"), "s", "String")
}

test "an interface method called with explicit type arguments runs on both targets (#9517)" {
  val e: Echo = R(n = 1)
  assertEqualInt(e.id[Int](5), 5, "Int")
  assertEqual(e.id[String]("s"), "s", "String")
}

// Value-type instantiations (#9533): the interface slot erases `U` to `object`, so a call
// whose result is returned straight from an expression body must unbox it.
record Pt {
  x: Int
  y: Int
}

interface Mapper {
  func map[U](self: in Self, d: in U): U
  func again[U](self: in Self, d: in U): U = self.map(d)
}

impl Mapper for R {
  func map[U](self: in R, d: in U): U = d
}

interface Conv[T] {
  func conv[U](self: in Self, x: in U, t: in T): U
}

impl Conv[Int] for R {
  func conv[V](self: in R, x: in V, t: in Int): V = x
}

interface Runner {
  func run(self: in Self, m: in Mapper): Int
}

impl Runner for R {
  func run(self: in R, m: in Mapper): Int = m.map(7)
}

record Caller {
  k: Int
  func call(self: in Caller, m: in Mapper): Int = m.map(self.k)
}

func retInt(m: in Mapper): Int = m.map(5)

func retLong(m: in Mapper): Long = m.map(8_i64)

func retDouble(m: in Mapper): Double = m.map(2.5)

func retBool(m: in Mapper): Bool = m.map(true)

func retPt(m: in Mapper): Pt = m.map(Pt(x = 3, y = 4))

func retStr(m: in Mapper): String = m.map("s")

func retAgain(m: in Mapper): Int = m.again(11)

func retConv(c: in Conv[Int]): Long = c.conv(12_i64, 0)

func retBlockInt(m: in Mapper): Int {
  m.map(13)
}

test "an expression-bodied function returns an interface generic method's Int result unboxed (#9533)" {
  val m: Mapper = R(n = 1)
  assertEqualInt(retInt(m), 5, "Int")
  assertEqualInt(retBlockInt(m), 13, "block body")
}

test "an expression-bodied function returns Long, Double, Bool and a by-value record unboxed (#9533)" {
  val m: Mapper = R(n = 1)
  assertEqualLong(retLong(m), 8_i64, "Long")
  assertTrue(retDouble(m) == 2.5, "Double")
  assertTrue(retBool(m), "Bool")
  val p = retPt(m)
  assertEqualInt(p.x, 3, "Pt.x")
  assertEqualInt(p.y, 4, "Pt.y")
  assertEqual(retStr(m), "s", "String")
}

test "a default interface method with its own type parameter at a value type (#9533)" {
  val m: Mapper = R(n = 1)
  assertEqualInt(retAgain(m), 11, "again at Int")
}

test "a generic interface's generic method at a value type (#9533)" {
  val c: Conv[Int] = R(n = 1)
  assertEqualLong(retConv(c), 12_i64, "conv at Long")
}

test "an impl method and a record method with an expression body return the unboxed result (#9533)" {
  val m: Mapper = R(n = 1)
  val r: Runner = R(n = 2)
  assertEqualInt(r.run(m), 7, "impl method")
  assertEqualInt(Caller(k = 14).call(m), 14, "record method")
}

test "explicit type arguments at a value type return the unboxed result (#9533)" {
  val m: Mapper = R(n = 1)
  assertEqualInt(m.map[Int](15), 15, "Int")
  assertEqualLong(m.map[Long](16_i64), 16_i64, "Long")
}
