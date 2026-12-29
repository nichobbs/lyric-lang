//! Record value and reference semantics (D157).
//!
//! A record with no `var` field is a value: it cannot be mutated, so whether a
//! backend copies or shares its storage is unobservable, and `.copy(...)` is
//! the way to derive a changed value.  A record with a `var` field has
//! identity: assignment, argument passing, returning, and storing in a field
//! or collection all share one instance, and a write through any binding
//! (including an `in` parameter) is seen through every other.  `.copy()` on a
//! mutable record makes a new, independent instance.
//!
//! These cases pin that behaviour identically on every backend, so a backend
//! that starts copying mutable records (or sharing a `.copy()` result) fails
//! here rather than silently changing program meaning.
//!
//!   lyric test --target dotnet lyric-compiler/lyric/record_semantics_self_test.l
//!   lyric test --target jvm    lyric-compiler/lyric/record_semantics_self_test.l
//!   lyric test --target native lyric-compiler/lyric/record_semantics_self_test.l
@test_module
package Lyric.RecordSemanticsSelfTest

import Std.Core
import Std.Collections
import Std.Testing

record Point {
  x: Int
  y: Int
}

ref record Counter {
  var n: Int
  label: String
}

ref record Cell {
  var v: Int
}

ref record Holder {
  var cell: Cell
  tag: String
}

ref record Slot[T] {
  var value: T
}

opaque type Vault[T] {
  var v: T
}

func distinctSlots[T](a: in Slot[T], b: in Slot[T]): Bool = a != b

interface Shape {
  func area(): Int
}

record Square {
  side: Int
}

record Rect {
  side: Int
}

ref record Pointer {
  var at: Int
}

impl Shape for Square {
  func area(): Int = self.side * self.side
}

impl Shape for Rect {
  func area(): Int = self.side
}

impl Shape for Pointer {
  func area(): Int = self.at
}

interface Keeper[T] {
  func held(): T
}

record Kept[T] {
  v: T
}

impl[T] Keeper[T] for Kept[T] {
  func held(): T = self.v
}

record Wrap {
  s: Shape
}

func square(n: in Int): Shape = Square(side = n)

func rect(n: in Int): Shape = Rect(side = n)

func cell(n: in Int): Keeper[Int] = Kept(v = n)

func same[T](a: in T, b: in T): Bool = a == b

func identity(c: in Counter): Counter = c

func bump(c: in Counter) {
  c.n = c.n + 1
}

func movedRight(p: in Point): Point = p.copy(x = p.x + 1)

test "an immutable record is unchanged by deriving a new value from it" {
  val p = Point(x = 1, y = 2)
  val q = movedRight(p)
  assertEqualInt(p.x, 1, "original x")
  assertEqualInt(q.x, 2, "derived x")
  assertEqualInt(q.y, 2, "derived y keeps the original")
}

test "assigning a mutable record shares the instance" {
  var a = Counter(n = 1, label = "a")
  var b = a
  b.n = 10
  assertEqualInt(a.n, 10, "write through the second binding is seen through the first")
}

test "a mutable record returned from a function is the same instance" {
  var a = Counter(n = 1, label = "a")
  var b = identity(a)
  b.n = 20
  assertEqualInt(a.n, 20, "write through the returned binding is seen by the caller")
}

test "a callee writes a mutable record through an in parameter" {
  val a = Counter(n = 1, label = "a")
  bump(a)
  bump(a)
  assertEqualInt(a.n, 3, "both writes are seen by the caller")
}

test "a mutable record stored in a list is shared with the list" {
  var a = Counter(n = 1, label = "a")
  val xs: List[Counter] = newList()
  xs.add(a)
  a.n = 30
  assertEqualInt(xs[0].n, 30, "a later write through the source is seen in the list")
  var b = xs[0]
  b.n = 31
  assertEqualInt(a.n, 31, "a write through an element read is seen through the source")
}

test "a mutable record held in a field is shared with the holder" {
  var h = Holder(cell = Cell(v = 1), tag = "h")
  var c = h.cell
  c.v = 40
  assertEqualInt(h.cell.v, 40, "write through the extracted field is seen through the holder")
  var h2 = h
  h2.cell = Cell(v = 41)
  assertEqualInt(h.cell.v, 41, "replacing a var field through a shared holder is seen by both")
}

test "copy on a mutable record makes an independent instance" {
  var a = Counter(n = 1, label = "a")
  var b = a.copy()
  b.n = 50
  assertEqualInt(a.n, 1, "the original is unchanged")
  assertEqualInt(b.n, 50, "the copy holds its own write")
  var c = a.copy(n = 7)
  c.n = 8
  assertEqualInt(a.n, 1, "a copy with an override is independent too")
}

// #10425: `==` / `!=` on an instance of a generic record with a `var` field
// compares identity, as on a non-generic one.
test "a generic mutable record compares by identity" {
  val a = Slot(value = 1)
  val b = Slot(value = 1)
  val c = a
  assertTrue(a != b, "two instances of equal content differ")
  assertTrue(not (a == b), "and are not equal")
  assertTrue(a == c, "one instance equals itself")
  assertTrue(not (a != c), "and does not differ from itself")
}

test "a generic mutable record of a reference type argument compares by identity" {
  val a = Slot(value = "x")
  val b = Slot(value = "x")
  assertTrue(a != b, "two instances of equal content differ")
  assertTrue(a == a, "one instance equals itself")
}

test "identity of a generic mutable record holds inside generic code" {
  val a = Slot(value = 1)
  val b = Slot(value = 1)
  assertTrue(distinctSlots(a, b), "two instances differ")
  assertTrue(not distinctSlots(a, a), "one instance does not")
}

test "a generic opaque type with a mutable field compares by identity" {
  val a = Vault(v = 1)
  val b = Vault(v = 1)
  assertTrue(a != b, "two instances of equal content differ")
  assertTrue(a == a, "one instance equals itself")
}

test "same concrete type, equal fields" {
  assertTrue(square(2) == square(2), "eq")
  assertTrue(not (square(2) != square(2)), "ne")
}

test "same concrete type, unequal fields" {
  assertTrue(square(2) != square(3), "ne")
}

test "different concrete types with equal fields" {
  assertTrue(square(2) != rect(2), "types differ")
  assertTrue(not (square(2) == rect(2)), "types differ eq")
}

test "a mutable record compares by identity" {
  val c = Pointer(at = 1)
  val a: Shape = c
  val b: Shape = c
  val d: Shape = Pointer(at = 1)
  assertTrue(a == b, "one instance")
  assertTrue(a != d, "two instances")
}

test "generic interface" {
  assertTrue(cell(1) == cell(1), "eq")
  assertTrue(cell(1) != cell(2), "ne")
}

test "inside generic code and inside a record" {
  assertTrue(same(square(2), square(2)), "generic eq")
  assertTrue(not same(square(2), rect(2)), "generic ne")
  assertTrue(Wrap(s = square(2)) == Wrap(s = square(2)), "record field eq")
  assertTrue(Wrap(s = square(2)) != Wrap(s = rect(2)), "record field ne")
}

record Named[T] {
  name: T
}

impl[T] Keeper[T] for Named[T] {
  func held(): T = self.name
}

func label(n: in String): Keeper[String] = Named(name = n)

test "generic interface over a heap generic record" {
  assertTrue(label("a") == label("a"), "eq")
  assertTrue(label("a") != label("b"), "ne")
}

test "lists of interface values" {
  val xs: List[Shape] = [square(2)]
  val ys: List[Shape] = [square(2)]
  val zs: List[Shape] = [rect(2)]
  assertTrue(xs == ys, "eq")
  assertTrue(xs != zs, "ne")
}

opaque type Token {
  id: Int
}

impl Shape for Token {
  func area(): Int = 1
}

func token(n: in Int): Shape = Token(id = n)

test "an opaque implementer compares by identity" {
  val t = token(1)
  assertTrue(t == t, "one instance")
  assertTrue(t != token(1), "two instances")
}

test "a list of interface values finds one by equality" {
  val xs: List[Shape] = [square(2), rect(3)]
  assertTrue(xs.contains(square(2)), "contains")
  assertTrue(not xs.contains(square(3)), "not contains")
}

record Box[T] {
  value: T
}

test "a generic record with no var field compares by value" {
  assertTrue(Box(value = 1) == Box(value = 1), "equal")
  assertTrue(Box(value = 1) != Box(value = 2), "unequal")
}
