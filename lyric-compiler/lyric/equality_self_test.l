//! equality_self_test.l — #1480: `==` / `!=` dispatch to the `@derive(Equals)`
//! structural-equality method for records and distinct types.
//!
//! Before this wiring, `==` on a record lowered to a static `Object.Equals`
//! call — reference equality for ref types — so two field-equal records
//! compared unequal.  `BEq`/`BNeq` now call the synthesised
//! `<Type>.equals(self, other)` (emitted by `Lyric.Derives`; it reaches codegen
//! only after #1796 stopped mono dropping it), so `==` is structural.
//!
//! Run in CI via native `lyric test` on both `--target dotnet` and `--target jvm`.  Imports only `Std.*`.
@test_module
package Lyric.EqualitySelfTest

import Std.Core
import Std.Testing

@derive(Equals)
record Point {
  x: Int
  y: Int
}

@derive(Equals)
record Named {
  id: Int
  name: String
}

@derive(Equals)
record Line {
  a: Point
  b: Point
}

@derive(Equals)
record Empty {
  // Distinct types also receive a synthesised `equals` from `Lyric.Derives`
  // (it compares the `value` field on both operands directly).
}

@derive(Equals)
type Score = Int

@derive(Equals)
type Tag = String

test "field-equal records compare == true" {
  val p1 = Point(x = 1, y = 2)
  val p2 = Point(x = 1, y = 2)
  assertTrue(p1 == p2, "(1,2) == (1,2)")
}

test "field-different records compare == false and != true" {
  val p1 = Point(x = 1, y = 2)
  val p3 = Point(x = 1, y = 9)
  val p4 = Point(x = 7, y = 2)
  assertTrue(not (p1 == p3), "(1,2) != (1,9) on y")
  assertTrue(p1 != p3, "!= true on y")
  assertTrue(p1 != p4, "!= true on x")
}

test "records with a String field compare structurally" {
  val a = Named(id = 1, name = "alice")
  val b = Named(id = 1, name = "alice")
  val c = Named(id = 1, name = "bob")
  assertTrue(a == b, "same id+name")
  assertTrue(a != c, "different name")
}

test "nested records compare structurally (recursive ==)" {
  val l1 = Line(a = Point(x = 1, y = 2), b = Point(x = 3, y = 4))
  val l2 = Line(a = Point(x = 1, y = 2), b = Point(x = 3, y = 4))
  val l3 = Line(a = Point(x = 1, y = 2), b = Point(x = 3, y = 5))
  assertTrue(l1 == l2, "equal nested lines")
  assertTrue(l1 != l3, "different nested b.y")
}

test "empty record is always == itself" {
  val e1 = Empty()
  val e2 = Empty()
  assertTrue(e1 == e2, "empty == empty")
}

// `==` participates in ordinary boolean expressions.
func samePoint(p: in Point, q: in Point): Bool {
  p == q
}

test "structural == composes in a boolean-returning function" {
  assertTrue(samePoint(Point(x = 5, y = 6), Point(x = 5, y = 6)), "func == true")
  assertTrue(not samePoint(Point(x = 5, y = 6), Point(x = 5, y = 7)), "func == false")
}

test "distinct types over Int compare structurally via @derive(Equals)" {
  val a = Score(42)
  val b = Score(42)
  val c = Score(99)
  assertTrue(a == b, "Score(42) == Score(42)")
  assertTrue(a != c, "Score(42) != Score(99)")
}

test "distinct types over String compare structurally" {
  val a = Tag("alpha")
  val b = Tag("alpha")
  val c = Tag("beta")
  assertTrue(a == b, "Tag(\"alpha\") == Tag(\"alpha\")")
  assertTrue(a != c, "Tag(\"alpha\") != Tag(\"beta\")")
}

// #1998: runtime codegen guard for @derive(Show) on distinct types.
// The synthesised `toString` must compile and produce output without crashing
// (the #1995 bug was a projection-method NRE and missing addPackageTokens
// registration for the `self.value` access in Show + Hash synthesizers).
@derive(Show)
type Label = String

@derive(Show)
type Count = Int

test "#1998: @derive(Show) on distinct type over String: toString compiles and runs" {
  val l = Label("events")
  val s = l.toString()
  assertTrue(s.length > 0, "Show(Label) toString is non-empty")
}

test "#1998: @derive(Show) on distinct type over Int: toString compiles and runs" {
  val c = Count(7)
  val s = c.toString()
  assertTrue(s.length > 0, "Show(Count) toString is non-empty")
}

type OpText = String derives Compare

type OpLetter = Char derives Compare

type OpFlag = Bool

type OpUInt = UInt derives Add, Sub, Div, Compare

type OpULong = ULong derives Add, Div, Compare

type OpByte = Byte derives Add, Compare

type OpCents = Long derives Add

type OpWrapped = OpCents derives Add

test "operators on a distinct String (#10580)" {
  assertTrue(OpText.from("x") == OpText.from("x"), "eq")
  assertTrue(OpText.from("x") != OpText.from("y"), "neq")
  assertTrue(OpText.from("a") < OpText.from("b"), "lt")
}

test "operators on distinct Char and Bool (#10580)" {
  assertTrue(OpLetter.from('a') == OpLetter.from('a'), "eq")
  assertTrue(OpLetter.from('a') < OpLetter.from('b'), "lt")
  assertTrue(OpFlag.from(true) != OpFlag.from(false), "bool")
}

test "operators on distinct UInt and ULong keep unsigned order and division (#10580)" {
  val big = OpUInt.from(3000000000u32)
  assertTrue(big > OpUInt.from(1u32), "unsigned order")
  assertTrue((big / OpUInt.from(2u32)) == OpUInt.from(1500000000u32), "unsigned div")
  var acc = big
  acc += OpUInt.from(1u32)
  assertTrue(acc == OpUInt.from(3000000001u32), "compound")
  val ul = OpULong.from(18446744073709551615u64)
  assertTrue(ul > OpULong.from(1u64), "ulong order")
  assertTrue((ul / OpULong.from(2u64)) == OpULong.from(9223372036854775807u64), "ulong div")
}

test "operators on a distinct Byte and on a distinct type over a distinct type (#10580)" {
  assertTrue(OpByte.from(200u8) > OpByte.from(100u8), "byte order")
  var b = OpByte.from(1u8)
  b += OpByte.from(2u8)
  assertTrue(b == OpByte.from(3u8), "byte compound")
  val w = OpWrapped.from(OpCents.from(2i64))
  assertTrue(w == w, "nested eq")
}

type NestedCents = Long derives Add

type NestedWrapped = NestedCents derives Add

type DistinctName = String derives Add

record NestedHolder {
  var total: NestedWrapped
  var name: DistinctName
}

record GenericHolder[T] {
  var total: NestedWrapped
  tag: T
}

func nested(n: in Long): NestedWrapped = NestedWrapped.from(NestedCents.from(n))

// #10610: `op=` goes through every distinct layer, and `String +=` through a distinct String.
test "compound assignment on nested and String distinct types (#10610)" {
  var total = nested(2i64)
  total += nested(3i64)
  assert(total.value.value == 5i64, "nested distinct local")
  var name = DistinctName.from("a")
  name += DistinctName.from("b")
  assertEqual(name.value, "ab", "distinct String local")
  val h = NestedHolder(total = nested(1i64), name = DistinctName.from("x"))
  h.total += nested(2i64)
  h.name += DistinctName.from("y")
  assert(h.total.value.value == 3i64, "nested distinct field")
  assertEqual(h.name.value, "xy", "distinct String field")
  val g: GenericHolder[Int] = GenericHolder(total = nested(1i64), tag = 1)
  g.total += nested(2i64)
  assert(g.total.value.value == 3i64, "nested distinct field of a generic record")
}
