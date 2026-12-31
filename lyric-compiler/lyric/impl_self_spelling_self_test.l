//! impl_self_spelling_self_test.l — runtime regression test for an `impl`
//! method that spells the target type where the interface slot says `Self`
//! (#8313 on dotnet, #8426 on the JVM).
//!
//! The interface slot erases `Self` to `object` / `Object`, so an impl method
//! declared `func takeFrom(self: in Box, other: in Box)` used to encode its own
//! `Box` signature and no longer matched the slot: `TypeLoadException` on
//! dotnet, `AbstractMethodError` for an interface-typed call on the JVM, where
//! the concrete call worked.  Covers an `in` parameter, an `inout` parameter
//! and the return position, called on the concrete receiver and through an
//! interface-typed binding.
//!
//! Also a record's own methods with `Self` inside a type argument, which dotnet
//! refused with I0004 (#10547).
//!
//!   lyric test --target dotnet lyric-compiler/lyric/impl_self_spelling_self_test.l
//!   lyric test --target jvm lyric-compiler/lyric/impl_self_spelling_self_test.l
@test_module
package Lyric.ImplSelfSpellingSelfTest

import Std.Core
import Std.Collections
import Std.Testing

record Box {
  n: Int
}

interface Taker {
  func takeFrom(self: in Self, other: in Self): Int
}

interface Merger {
  func merged(self: in Self, other: in Self): Self
}

interface Absorber {
  func absorb(self: in Self, other: inout Self): Int
}

impl Taker for Box {
  func takeFrom(self: in Box, other: in Box): Int {
    self.n + other.n
  }
}

impl Merger for Box {
  func merged(self: in Box, other: in Box): Box {
    Box(n = self.n * 10 + other.n)
  }
}

impl Absorber for Box {
  func absorb(self: in Box, other: inout Box): Int {
    val total = self.n + other.n
    other = Box(n = 0)
    total
  }
}

test "in parameter spelled as the target type" {
  assertEqualInt(Box(n = 1).takeFrom(Box(n = 2)), 3, "concrete receiver")
}

test "in parameter through an interface-typed binding" {
  val t: Taker = Box(n = 4)
  assertEqualInt(t.takeFrom(Box(n = 5)), 9, "interface dispatch")
}

test "return position spelled as the target type" {
  val m = Box(n = 1).merged(Box(n = 2))
  assertEqualInt(m.n, 12, "merged value")
}

test "inout parameter spelled as the target type" {
  var other = Box(n = 7)
  val total = Box(n = 3).absorb(other)
  assertEqualInt(total, 10, "sum before reset")
  assertEqualInt(other.n, 0, "inout write-back")
}

test "return position through an interface-typed binding" {
  val m: Merger = Box(n = 4)
  val r: Merger = m.merged(Box(n = 5))
  val again = r.merged(Box(n = 6))
  assertEqualInt(Box(n = 1).merged(Box(n = 2)).n, 12, "concrete merge still works")
}

test "inout parameter through a binding of the implementing type" {
  val a: Box = Box(n = 3)
  var other = Box(n = 7)
  assertEqualInt(a.absorb(other), 10, "sum before reset")
  assertEqualInt(other.n, 0, "inout write-back")
}

record Num {
  n: Int

  func plus(self: in Num, o: in Option[Self]): Int {
    match o {
      case Some(x) -> self.n + x.n
      case None -> self.n + 100
    }
  }

  func maybe(self: in Num): Option[Self] = Some(self)

  func twice(self: in Num): List[Self] {
    val xs: List[Num] = newList()
    xs.add(self)
    xs.add(self)
    xs
  }

  func sum(self: in Num, xs: in List[Self]): Int {
    var total = self.n
    for x in xs {
      total = total + x.n
    }
    total
  }

  func via(self: in Num, f: in (Self) -> Int): Int = f(self)
}

record Wrap[T] {
  v: T

  func pick(self: in Wrap[T], o: in Option[Self]): T {
    match o {
      case Some(w) -> w.v
      case None -> self.v
    }
  }
}

test "a record method takes Self inside a type argument (#10547)" {
  val a = Num(n = 2)
  assertEqualInt(a.plus(None), 102, "Option[Self] None")
  assertEqualInt(a.plus(Some(Num(n = 5))), 7, "Option[Self] Some")
  assertEqualInt(a.sum(a.twice()), 6, "List[Self] in and out")
  assertEqualInt(a.via({ x: Num -> x.n * 3 }), 6, "Self in a function type")
}

test "a record method returns Self inside a type argument (#10547)" {
  match Num(n = 4).maybe() {
    case Some(x) -> assertEqualInt(x.n, 4, "Option[Self] result")
    case None -> assertTrue(false, "expected Some")
  }
}

test "a generic record method takes Self inside a type argument (#10547)" {
  val a = Wrap(v = "a")
  assertEqual(a.pick(Some(Wrap(v = "b"))), "b", "Some")
  assertEqual(a.pick(None), "a", "None")
}

protected type Gate {
  var seen: Int = 0
  entry note(o: in Option[Self]): Int {
    match o {
      case Some(_) -> 1
      case None -> 2
    }
  }
}

test "a protected type's entry takes Self inside a type argument (#10547)" {
  val g = Gate()
  val none: Int = g.note(None)
  assertEqualInt(none, 2, "None")
  val some: Int = g.note(Some(Gate()))
  assertEqualInt(some, 1, "Some")
}
