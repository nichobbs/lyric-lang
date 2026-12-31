//! tir_headers_jvm_self_test.l - the JVM backend's record, union, protected and opaque classes are built from the
//! typed IR's type declarations (docs/70 phase 4, #8894).  Each shape below has its own field descriptor rule; a wrong one is a
//! `NoSuchFieldError`, a `VerifyError` or a `ClassCastException` when the value is built or read.
@test_module
package Jvm.TirHeadersSelfTest

import Std.Core
import Std.Collections
import Std.Testing

alias Count = Int

record Box[T] {
  item: T
}

union Tree[T] {
  case Leaf(value: T)
  case Branch(left: Box[T], right: Box[UInt])
}

record Slices[T] {
  items: slice[T]
}

union Carried[T] {
  case Has(items: slice[T])
  case Nothing
}

record Holder {
  small: Box[Int]
  wide: Box[UInt]
  bytes: slice[Byte]
  chars: slice[Char]
  names: slice[String]
  items: List[Int]
  table: Map[String, Int]
  fixed: array[3, Int]
  pair: (Int, String)
  maybe: Option[Int]
  next: (Int) -> Int
  n: Count
  u: Unit
}

ref record Cell[T] {
  var value: T
}

union Shape {
  case Circle(Double)
  case Rect(Double, Double)
  case Empty
}

exposed record Point {
  x: Long
  y: Byte
}

protected type Register[T] {
  var value: T
  var writes: Int = 0
  entry write(v: in T): Unit {
    value = v
    writes = writes + 1
  }
  func read(): T = value
  func count(): Int = writes
}

protected type Window[N: Nat] {
  var cells: array[N, Int]
  var head: Box[Int] = Box(item = 0)
  var bytes: slice[Byte] = [7u8]
  entry put(v: in Int): Unit {
    cells[head.item] = v
    head = Box(item = (head.item + 1) % N)
  }
  func sum(): Int {
    var t = 0
    for x in cells {
      t = t + x
    }
    t + bytes.length
  }
}

protected type Ring__Vx[N: Nat] {
  var cells: array[N, Int]
  func size(): Int = cells.length
}

protected type Holds[T] {
  var items: slice[T]
  func size(): Int = items.length
}

opaque type Sealed {
  boxed: Box[Int]
  wide: Box[UInt]
  names: slice[String]
  n: Count
  u: Unit
}

func inc(n: in Int): Int {
  n + 1
}

test "fields of every header shape hold and return their values" {
  val strs: List[Int] = newList()
  strs.add(4)
  val table: Map[String, Int] = newMap()
  table.add("a", 1)
  val h = Holder(
    small = Box(item = 7),
    wide = Box(item = 9u32),
    bytes = [1u8, 2u8],
    chars = ['a'],
    names = ["x"],
    items = strs,
    table = table,
    fixed = [1, 2, 3],
    pair = (1, "b"),
    maybe = Some(value = 5),
    next = inc,
    n = 3,
    u = ()
  )
  assertEqualInt(h.small.item, 7, "a same-package generic record field")
  assertEqual(toString(h.wide.item), "9", "a generic record field at an unsigned argument")
  assertEqualInt(h.bytes.length, 2, "a byte slice")
  assertEqualInt(h.chars.length, 1, "a char slice")
  assertEqualInt(h.names.length, 1, "an object slice")
  assertEqualInt(h.items.count, 1, "a list")
  assertEqualInt(h.table.count, 1, "a map")
  assertEqualInt(h.fixed[2], 3, "a primitive array")
  val (first, _) = h.pair
  assertEqualInt(first, 1, "a tuple")
  assertEqualInt(unwrapOr(h.maybe, 0), 5, "an option")
  val step = h.next
  assertEqualInt(step(h.n), 4, "a function field")
}

test "a slice over a type parameter is held whatever its element" {
  val bytes = Slices(items = [1u8, 2u8, 3u8])
  assertEqualInt(bytes.items.length, 3, "a byte array")
  val words = Slices(items = ["a", "b"])
  assertEqualInt(words.items.length, 2, "an object array")
  match Has(items = [1u8]) {
    case Has(items) -> assertEqualInt(items.length, 1, "a case field")
    case Nothing -> assertTrue(false, "a payload")
  }
}

test "union case fields hold and return their values" {
  val t: Tree[Int] = Branch(left = Box(item = 3), right = Box(item = 4u32))
  match t {
    case Leaf(_) -> assertTrue(false, "a branch")
    case Branch(l, r) -> {
      assertEqualInt(l.item, 3, "a generic record case field")
      assertEqual(toString(r.item), "4", "a case field at an unsigned argument")
    }
  }
  match Rect(2.0, 3.0) {
    case Rect(w, h) -> assertTrue(w * h == 6.0, "positional fields")
    case _ -> assertTrue(false, "a rectangle")
  }
}

test "mutable and exposed records compare as their fields say" {
  val a = Cell(value = 1)
  val b = Cell(value = 1)
  assertTrue(a != b, "a record with a var field has identity")
  a.value = 2
  assertEqualInt(a.value, 2, "a var field is written")
  val p = Point(x = 5i64, y = 2u8)
  val q = Point(x = 5i64, y = 2u8)
  assertTrue(p == q, "a record without var fields compares by fields")
}

test "protected fields hold and return their values" {
  val r = Register(value = 1u32)
  r.write(5u32)
  assertEqual(toString(r.read()), "5", "a field over a type parameter")
  assertEqualInt(r.count(), 1, "a defaulted field")
  val h = Holds(items = [1u8, 2u8])
  assertEqualInt(h.size(), 2, "a slice over a type parameter")
}

test "each value of a value-generic protected type has its own class" {
  val a: array[2, Int] = [0, 0]
  val b: array[3, Int] = [0, 0, 0]
  val x = Window(cells = a)
  val y = Window(cells = b)
  x.put(1)
  x.put(2)
  x.put(3)
  y.put(4)
  assertEqualInt(x.sum(), 6, "the shorter window wrapped")
  assertEqualInt(y.sum(), 5, "the longer window")
  val c: array[4, Int] = [0, 0, 0, 0]
  assertEqualInt(Ring__Vx(cells = c).size(), 4, "a declared name that holds __V")
}

test "opaque fields hold and return their values" {
  val s = Sealed(boxed = Box(item = 3), wide = Box(item = 4u32), names = ["a", "b"], n = 2, u = ())
  assertEqualInt(s.boxed.item, 3, "a generic record field")
  assertEqual(toString(s.wide.item), "4", "a generic record field at an unsigned argument")
  assertEqualInt(s.names.length, 2, "an object slice")
  assertEqualInt(s.n, 2, "an aliased field")
  val u: Unit = s.u
  assertEqual(toString(u), toString(()), "a Unit field reads back")
}
