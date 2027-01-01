//! method_contracts_self_test.l — runtime regression test for contracts on
//! record-body methods, `impl` methods, and interface methods (#7223).
//!
//! Before the fix, `Lyric.ContractElaborator` only elaborated top-level
//! `IFunc` items: `requires:` / `ensures:` on a method declared inside a
//! `record { }` body or an `impl` block were parsed and silently dropped, and
//! the clauses an interface declares on its methods were never applied to the
//! implementations.  The elaborator now lowers record-body and impl methods
//! like any other function and conjoins each interface method's clauses
//! (renamed positionally into the implementing method's parameter names) with
//! the impl's own.
//!
//! The last two cases pin the violation message (#7225): each synthesized
//! assert names the violation kind, the owning function and the clause as
//! written, instead of a bare "assertion failed".
//!
//! Run by the native `lyric test` on BOTH targets:
//!   lyric test --target dotnet lyric-compiler/lyric/method_contracts_self_test.l
//!   lyric test --target jvm    lyric-compiler/lyric/method_contracts_self_test.l
//! Imports only `Std.*` (no `LYRIC_LOAD_COMPILER=1`).
@test_module
package Lyric.MethodContractsSelfTest

import Std.Core
import Std.Testing

record Box {
  v: Int
  func scaled(self: in Box, k: in Int): Int
    requires: k > 0
    ensures: result == self.v * k
  {
    self.v * k
  }
}

interface Shape {
  func area(self: in Self, scale: in Int): Int
    requires: scale > 0
    ensures: result >= 0

  func label(self: in Self, prefix: in String): String
    requires: prefix.length > 0
}

record Square {
  side: Int
}

// Renames the interface's `scale` parameter to `s`: the inherited clause must
// follow the rename.
impl Shape for Square {
  func area(self: in Square, s: in Int): Int {
    self.side * self.side * s
  }

  func label(self: in Square, prefix: in String): String
    requires: prefix.length < 10
  {
    prefix + "square"
  }
}

record Broken {
  n: Int
}

// Violates the interface's inherited `ensures: result >= 0`.
impl Shape for Broken {
  func area(self: in Broken, scale: in Int): Int {
    0 - self.n * scale
  }

  func label(self: in Broken, prefix: in String): String {
    prefix
  }
}

// A generic interface's clauses, including one that names its type parameter, are checked in every
// implementation at the arguments it gives (#10602).
@pure
func same[U](a: in U, b: in U): Bool
  where U: Equals
{
  a == b
}

interface Store[T] {
  func put(self: in Self, level: in Int, tag: in T, other: in T): Int
    requires: level >= 0
    requires: { x: T -> x == other }(tag)
    ensures: result >= level
}

record Shelf {
  base: Int
}

impl Store[String] for Shelf {
  func put(self: in Shelf, level: in Int, tag: in String, other: in String): Int {
    self.base + level
  }
}

record Holder[U] {
  item: U
}

impl[U] Store[U] for Holder[U]
  where U: Equals
{
  func put(self: in Holder[U], level: in Int, tag: in U, other: in U): Int {
    level
  }
}

// An implementation that swaps the interface's parameter names: the inherited clause follows them by position.
interface Ordered {
  func sub(self: in Self, a: in Int, b: in Int): Int
    requires: a >= b
}

record Differ {
  n: Int
}

impl Ordered for Differ {
  func sub(self: in Differ, b: in Int, a: in Int): Int
    requires: a >= 0
  {
    b - a
  }
}

// An inherited clause that reads a `Self` parameter reads it as the interface (#10393).
interface Floored {
  @pure
  func base(self: in Self): Int

  func join(self: in Self, other: in Self): Int
    requires: other.base() > 0
}

record Shaft {
  floor: Int
}

impl Floored for Shaft {
  @pure
  func base(self: in Shaft): Int {
    self.floor
  }

  func join(self: in Shaft, other: in Shaft): Int {
    other.floor
  }
}

func areaOf(sh: in Shape, scale: in Int): Int {
  sh.area(scale)
}

test "record method: satisfied requires/ensures returns the value" {
  val b = Box(v = 3)
  assertEqualInt(b.scaled(4), 12, "scaled(4) on v = 3")
}

test "record method: violated requires is enforced" {
  assertPanics("k = 0 violates requires: k > 0", { -> val _ = Box(v = 3).scaled(0) })
}

test "impl method: inherited requires is enforced under a renamed parameter" {
  assertEqualInt(Square(side = 2).area(3), 12, "area(3) on side 2")
  assertPanics("scale -1 violates the interface's requires", { -> val _ = Square(side = 2).area(-1) })
}

test "impl method: inherited requires is enforced through an interface-typed value" {
  assertEqualInt(areaOf(Square(side = 2), 1), 4, "dispatch through Shape")
  assertPanics("scale 0 through Shape violates requires", { -> val _ = areaOf(Square(side = 2), 0) })
}

test "impl method: inherited ensures is enforced" {
  assertPanics("negative area violates ensures: result >= 0", { -> val _ = Broken(n = 5).area(1) })
}

test "impl method: own and inherited requires are both enforced" {
  assertEqual(Square(side = 1).label("big "), "big square", "label with a valid prefix")
  assertPanics("empty prefix violates the interface's requires", { -> val _ = Square(side = 1).label("") })
  assertPanics("long prefix violates the impl's own requires", { -> val _ = Square(side = 1).label("far too long ") })
}

// Violation messages name the kind, the owning function and the clause (#7225).
test "violation message: precondition names the owner and the clause" {
  assertPanicsWith(
    "record method precondition message",
    "PreconditionViolated: Lyric.MethodContractsSelfTest.Box.scaled requires k > 0",
    { -> val _ = Box(v = 3).scaled(0) }
  )
}

test "violation message: inherited postcondition names the implementing method" {
  assertPanicsWith(
    "inherited postcondition message",
    "PostconditionViolated: Lyric.MethodContractsSelfTest.Broken.area ensures result >= 0",
    { -> val _ = Broken(n = 5).area(1) }
  )
}

// An interface default method carrying a contract, inherited un-overridden:
// `Lyric.ImplDefaults` copies it into the impl clauses and all, and the
// elaborator must not assert the same clause a second time (#7291).
ref record Tally {
  var n: Int
}

val evaluations: Tally = Tally(n = 0)

// Deliberately impure: it counts how many times the clause below is
// evaluated.  `@pure` is a declaration the compiler trusts, not a property
// it verifies, so the clause may call it (T0133, #7228).
@pure
func counted(ok: in Bool): Bool {
  evaluations.n = evaluations.n + 1
  ok
}

interface Greeter {
  func greet(self: in Self, name: in String): String
    requires: counted(name.length > 0)
  {
    "hello " + name
  }
}

record Plain {
  tag: Int
}

impl Greeter for Plain {
}

test "inherited default method: its precondition is evaluated exactly once per call" {
  val before = evaluations.n
  assertEqual(Plain(tag = 1).greet("ann"), "hello ann", "default method result")
  assertEqualInt(evaluations.n - before, 1, "one evaluation of the inherited requires")
  assertPanics("empty name violates the default method's requires", { -> val _ = Plain(tag = 1).greet("") })
}

// An inherited clause may call a method of the interface through `self`: it is
// the implementation's method that runs (#10566).
interface Gauge {
  @pure
  func floor(self: in Self): Int

  func set(self: in Self, level: in Int): Int
    requires: level >= self.floor()

  func reset(self: in Self): Int
    ensures: result == self.floor()
}

record Dial {
  low: Int
}

impl Gauge for Dial {
  @pure
  func floor(self: in Dial): Int {
    self.low
  }

  func set(self: in Dial, level: in Int): Int {
    level
  }

  func reset(self: in Dial): Int {
    self.low
  }
}

test "impl method: an inherited clause calls the implementation's method through self" {
  val g: Gauge = Dial(low = 3)
  assertEqualInt(g.set(4), 4, "4 is above the floor")
  assertEqualInt(g.reset(), 3, "reset returns the floor")
  assertEqualInt(Dial(low = 5).set(6), 6, "a direct call")
  assertPanics("below the floor through the interface", { -> val _ = g.set(2) })
  assertPanics("below the floor on the record", { -> val _ = Dial(low = 5).set(4) })
}

test "generic interface clauses are checked in an impl at a concrete argument" {
  val s = Shelf(base = 1)
  assertEqualInt(s.put(2, "a", "a"), 3, "satisfied clauses")
  assertPanics("level < 0 violates the interface's requires", { -> val _ = s.put(-1, "a", "a") })
  assertPanics("a clause over the type parameter is checked", { -> val _ = s.put(1, "a", "b") })
}

test "generic interface clauses are checked in a generic impl" {
  val h: Holder[Int] = Holder(item = 1)
  assertEqualInt(h.put(2, 7, 7), 2, "satisfied clauses")
  assertPanics("a clause over the type parameter is checked", { -> val _ = h.put(1, 7, 8) })
}

test "an impl may swap the interface's parameter names" {
  val d = Differ(n = 0)
  assertEqualInt(d.sub(5, 2), 3, "the interface's a >= b holds by position")
  assertPanics("the inherited clause reads the positional arguments", { -> val _ = d.sub(2, 5) })
  assertPanics("the impl's own clause reads its own names", { -> val _ = d.sub(5, -1) })
}

test "an inherited clause over a Self parameter is checked" {
  val a = Shaft(floor = 1)
  assertEqualInt(a.join(Shaft(floor = 2)), 2, "the other shaft's floor is above zero")
  assertPanics("other.base() > 0 is violated", { -> val _ = a.join(Shaft(floor = 0)) })
}
