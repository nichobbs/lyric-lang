//! collection_set_self_test.l - `xs.set(i, v)` and `m.set(k, v)` (docs/01 section 5.6, D694, #9542).
//!
//! Run by `lyric test` on both targets, imports only `Std.*`:
//!
//!   lyric test lyric-compiler/lyric/collection_set_self_test.l
//!   lyric test --target jvm lyric-compiler/lyric/collection_set_self_test.l
//!
//! The expectations are the language's, not one backend's: `set` stores as the indexed assignment does, so the TIR
//! port of the MSIL backend (docs/70 phase 4c) must pass the same cases.
@test_module
package Lyric.CollectionSetSelfTest

import Std.Core
import Std.Collections
import Std.Testing

test "List[Int].set replaces an element" {
  val xs: List[Int] = newList()
  xs.add(1)
  xs.add(2)
  xs.set(0, 5)
  assertEqualInt(xs[0], 5, "replaced")
  assertEqualInt(xs[1], 2, "neighbour untouched")
  assertEqualInt(xs.count, 2, "count unchanged")
}

test "List[String].set replaces a reference element" {
  val xs: List[String] = newList()
  xs.add("a")
  xs.add("b")
  xs.set(1, "z")
  assertEqual(xs[0], "a", "first")
  assertEqual(xs[1], "z", "second")
}

test "List[Long].set widens an Int literal" {
  val xs: List[Long] = newList()
  xs.add(1)
  xs.set(0, 7)
  assertTrue(xs[0] == 7, "widened")
}

test "List.set agrees with indexed assignment" {
  val a: List[Int] = newList()
  val b: List[Int] = newList()
  a.add(0)
  a.add(0)
  b.add(0)
  b.add(0)
  a.set(1, 9)
  b[1] = 9
  assertEqualInt(a[1], b[1], "same store")
}

test "List.set outside the list raises and leaves it unchanged" {
  val xs: List[Int] = newList()
  xs.add(1)
  assertPanics("set past the end", { -> xs.set(3, 5) })
  assertEqualInt(xs[0], 1, "unchanged")
}

test "Map.set adds and replaces an entry" {
  val m: Map[String, Int] = newMap()
  m.set("a", 1)
  m.set("a", 2)
  m.set("b", 3)
  assertEqualInt(unwrapOr(mapGet(m, "a"), 0), 2, "replaced")
  assertEqualInt(unwrapOr(mapGet(m, "b"), 0), 3, "added")
  assertEqualInt(m.count, 2, "two entries")
}

test "Map[Int, String].set stores a reference value" {
  val m: Map[Int, String] = newMap()
  m.set(1, "x")
  m.set(1, "y")
  assertEqual(unwrapOr(mapGet(m, 1), ""), "y", "replaced")
  assertEqualInt(m.count, 1, "one entry")
}
