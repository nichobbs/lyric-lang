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
import Std.Collections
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

// #9555: a method's own type parameter is a real generic parameter on `--target dotnet`, so a
// container of it is the caller's instantiation and nothing is converted at the call.
interface Wrapper {
  func wrapOpt[U](self: in Self, d: in U): Option[U]
  func wrapList[U](self: in Self, d: in U): List[U]
  func keep[U](self: in Self, xs: in List[U], d: in U): List[U]
  func both[U](self: in Self, d: in U): Result[U, String]
  func viaClosure[U](self: in Self, d: in U): U
  func counted[U](self: in Self, d: in U, times: in Int): List[U]
  func twice[U](self: in Self, d: in U): List[U] = self.counted(d, 2)
}

impl Wrapper for R {
  func wrapOpt[U](self: in R, d: in U): Option[U] = Some(d)

  func wrapList[U](self: in R, d: in U): List[U] {
    val xs: List[U] = newList()
    xs.add(d)
    xs
  }

  func keep[U](self: in R, xs: in List[U], d: in U): List[U] {
    xs.add(d)
    xs
  }

  func both[U](self: in R, d: in U): Result[U, String] = if self.n > 0 { Ok(d) } else { Err("none") }

  func viaClosure[U](self: in R, d: in U): U {
    val get = { -> d }
    get()
  }

  func counted[U](self: in R, d: in U, times: in Int): List[U] {
    var made = 0
    val xs: List[U] = newList()
    val add = { -> xs.add(d) }
    while made < times {
      add()
      made += 1
    }
    xs
  }
}

test "a generic interface method's Option, Result and List are the caller's instantiation (#9555)" {
  val w: Wrapper = R(n = 1)
  val o: Option[Int] = w.wrapOpt(9)
  match o {
    case Some(v) -> assertEqualInt(v, 9, "Option[Int]")
    case None -> assert(false, "expected Some")
  }
  val s: Option[String] = w.wrapOpt("a")
  assertEqual(s.unwrapOr("none"), "a", "Option[String]")
  val xs: List[Int] = w.wrapList(10)
  assertEqualInt(xs[0], 10, "List[Int]")
  val r: Result[Pt, String] = w.both(Pt(x = 1, y = 2))
  match r {
    case Ok(p) -> assertEqualInt(p.x + p.y, 3, "Result of a record")
    case Err(_) -> assert(false, "expected Ok")
  }
}

test "a list returned by a generic interface method is the list the method was given (#9555)" {
  val w: Wrapper = R(n = 1)
  val mine: List[Long] = newList()
  val back = w.keep(mine, 4_i64)
  back.add(5_i64)
  assertEqualInt(mine.count, 2, "the same list")
  assert(mine[1] == 5_i64, "the addition is visible")
}

test "closures and a default method inside a generic interface method (#9555)" {
  val w: Wrapper = R(n = 1)
  assertEqualInt(w.viaClosure(7), 7, "Int through a closure")
  assertEqual(w.viaClosure("z"), "z", "String through a closure")
  val ys = w.twice(3)
  assertEqualInt(ys.count, 2, "two")
  assertEqualInt(ys[1], 3, "elements")
}

interface Tagged[T] {
  func pair[U](self: in Self, tag: in T, d: in U): List[U]
  func tagOf[U](self: in Self, tag: in T, d: in U): T
}

impl Tagged[String] for R {
  func pair[U](self: in R, tag: in String, d: in U): List[U] {
    val xs: List[U] = newList()
    xs.add(d)
    xs
  }

  func tagOf[U](self: in R, tag: in String, d: in U): String = tag
}

test "a generic interface with a generic method (#9555)" {
  val t: Tagged[String] = R(n = 1)
  val xs: List[Int] = t.pair("k", 12)
  assertEqualInt(xs[0], 12, "U")
  assertEqual(t.tagOf("k", 3), "k", "T")
}

record Holder[T] {
  value: T
}

interface Pairing {
  func paired[U](self: in Self, d: in U): List[U]
  func same[U](self: in Self, a: in U, b: in U): Bool
  func zero[U](self: in Self, d: in U): U
}

impl[T] Pairing for Holder[T] {
  func paired[U](self: in Holder[T], d: in U): List[U] {
    val xs: List[U] = newList()
    xs.add(d)
    xs.add(d)
    xs
  }

  func same[U](self: in Holder[T], a: in U, b: in U): Bool = a == b

  func zero[U](self: in Holder[T], d: in U): U {
    var last = d
    for x in self.paired(d) {
      last = x
    }
    last
  }
}

impl Pairing for R {
  func paired[U](self: in R, d: in U): List[U] {
    val xs: List[U] = newList()
    xs.add(d)
    xs
  }

  func same[U](self: in R, a: in U, b: in U): Bool = a == b

  func zero[U](self: in R, d: in U): U = self.paired(d)[0]
}

test "generic methods of an impl for a generic record (#9555)" {
  val h: Pairing = Holder(value = "v")
  val xs: List[Int] = h.paired(4)
  assertEqualInt(xs.count, 2, "two")
  assert(h.same(3, 3), "equal values")
  assert(not h.same("a", "b"), "unequal values")
  assertEqualInt(h.zero(6), 6, "through a for loop")
}

test "direct calls of a record's generic methods (#9555)" {
  val r = R(n = 1)
  val xs: List[Long] = r.paired(3_i64)
  assert(xs[0] == 3_i64, "Long list")
  assertEqual(r.zero("q"), "q", "a self call")
  val h = Holder(value = 1)
  assert(h.same(true, true), "direct on a generic record")
}
