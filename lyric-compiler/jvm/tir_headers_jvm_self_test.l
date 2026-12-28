//! tir_headers_jvm_self_test.l - the JVM backend's record and union classes are built from the typed IR's type
//! declarations (docs/70 phase 4, #8894).  Each shape below has its own field descriptor rule; a wrong one is a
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
