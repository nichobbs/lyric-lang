//! `List[T].toList()` is a shallow copy (#9541, D918): a `List` of the same
//! element type that later writes to the source do not reach, and the other way
//! round, on every target.
//!
//!   lyric test --target dotnet lyric-compiler/lyric/list_tolist_self_test.l
//!   lyric test --target jvm    lyric-compiler/lyric/list_tolist_self_test.l
@test_module
package Lyric.ListToListSelfTest

import Std.Core
import Std.Collections
import Std.Testing

test "toList copies the elements of a List" {
  val xs: List[Int] = newList()
  xs.add(1)
  xs.add(2)
  xs.add(3)
  val copy = xs.toList()
  assertEqualInt(copy.count, 3, "count")
  assertEqualInt(copy[0], 1, "first")
  assertEqualInt(copy[2], 3, "last")
}

test "the copy is independent of the source" {
  val xs: List[Int] = newList()
  xs.add(10)
  val copy = xs.toList()
  xs.add(20)
  copy.add(30)
  assertEqualInt(xs.count, 2, "source count")
  assertEqualInt(xs[0], 10, "source first")
  assertEqualInt(copy.count, 2, "copy count")
  assertEqualInt(copy[0], 10, "copy first")
  assertEqualInt(copy[1], 30, "copy second")
}

test "toList of an empty List is an empty List" {
  val xs: List[String] = newList()
  val copy: List[String] = xs.toList()
  assertEqualInt(copy.count, 0, "count")
  copy.add("a")
  assertEqualInt(xs.count, 0, "source unchanged")
}

test "toList of a List of references copies the references" {
  val xs: List[String] = newList()
  xs.add("a")
  xs.add("b")
  val copy = xs.toList()
  assertTrue(copy[1] == "b", "element")
}

func duplicate[T](xs: in List[T]): List[T] {
  xs.toList()
}

test "toList through a generic List[T] parameter copies too" {
  val xs: List[Int] = newList()
  xs.add(4)
  xs.add(5)
  val copy = duplicate(xs)
  xs.add(6)
  assertEqualInt(copy.count, 2, "copy count")
  assertEqualInt(copy[1], 5, "copy second")
  assertEqualInt(xs.count, 3, "source count")
}

interface Listy {
  func toList(self: in Self): Int
}

record Box {
  n: Int
}

impl Listy for Box {
  func toList(self: in Box): Int {
    self.n + 40
  }
}

func throughInterface(l: in Listy): Int {
  l.toList()
}

test "a user type's own toList is not the List copy" {
  val b = Box(n = 2)
  val l: Listy = b
  assertEqualInt(b.toList(), 42, "direct")
  assertEqualInt(l.toList(), 42, "through the interface")
  assertEqualInt(throughInterface(l), 42, "through a parameter")
}
