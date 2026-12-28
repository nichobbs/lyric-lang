//! #1727 (inference slice): the monomorphizer now (a) receives the stdlib's
//! pure-Lyric generic `pub func`s as imported generics, (b) rewrites impl- and
//! interface-method bodies, and (c) infers types through `self.field`
//! projections and `Map`/`List` indexing.  Together these let a call like
//! `unwrapOr(self.items[i], d)` specialise into a concrete copy so its return
//! type stays concrete and a consumer `match` finds the right arm.
//!
//! Scope: pure-Lyric stdlib generics whose type argument is inferable at the
//! call site (here via the `default` argument), exercised from free functions
//! and impl methods over reference-typed payloads.  Generics whose bodies call
//! a kernel extern (`mapGet` -> `tryGetValue`), value-type specialisations, and
//! non-inferable call shapes (`isSome(None)`) need further self-hosted codegen
//! work and are tracked separately.
//!
//! MSIL target only; JVM-target parity for same-package generic specialization
//! is tracked in #1707.
@test_module
package Lyric.StdlibGenericMonoSelfTest

import Std.Core
import Std.Collections
import Std.String
import Std.Testing

// ── Free-function call sites ────────────────────────────────────────────────
test "unwrapOr on Some/None specialises and round-trips (String)" {
  assertEqual(unwrapOr(Some(value = "hit"), "fb"), "hit", "Some -> payload")
  assertEqual(unwrapOr(None, "fb"), "fb", "None -> fallback")
}

test "unwrapOr specialises independently per call site" {
  assertEqual(unwrapOr(Some(value = "a"), "x"), "a", "Some(a)")
  assertEqual(unwrapOr(Some(value = "b"), "x"), "b", "Some(b)")
}

// ── Impl-method call sites: exercises the Phase-2 IImpl rewrite plus
//    self-typing and List/Map index inference feeding the generic call. ───────
record Bag {
  opts: List[Option[String]]
}

interface Reader {
  func firstOr(b: in Bag, fallback: in String): String
}

record BagReader {
}

impl Reader for BagReader {
  func firstOr(
    // `b.opts[0]` is `Option[String]` (List index inference + `self`-free member
    // projection on the parameter `b`); `unwrapOr` must specialise to
    // `unwrapOr__String` so its `String` return is concrete and this method's
    // own `match`-free return type checks.
    b: in Bag,
    fallback: in String,
  ): String {
    if b.opts.count > 0 {
      unwrapOr(b.opts[0], fallback)
    } else {
      fallback
    }
  }
}

test "impl method specialises unwrapOr on a List[Option[String]] field" {
  val opts: List[Option[String]] = newList()
  opts.add(Some(value = "present"))
  val bag = Bag(opts = opts)
  val r: Reader = BagReader()
  assertEqual(r.firstOr(bag, "missing"), "present", "firstOr -> Some payload")
}

// ── ESelf inference path ─────────────────────────────────────────────────────
//
// The previous impl test projects through a *named parameter* `b.opts`, which
// resolves via the regular field-projection arm in `inferExprTE`.  This case
// reaches the generic call through `self.store.items[i]` instead, exercising
// the `ESelf -> mapGet(env, "self")` branch that PR #1753 added specifically
// for this pattern.
record Store {
  items: List[Option[String]]
}

interface Lookup {
  func first(fallback: in String): String
}

record StoreImpl {
  store: Store
}

impl Lookup for StoreImpl {
  func first(fallback: in String): String {
    if self.store.items.count > 0 {
      unwrapOr(self.store.items[0], fallback)
    } else {
      fallback
    }
  }
}

test "impl method specialises unwrapOr via self.field projection" {
  val items: List[Option[String]] = newList()
  items.add(Some(value = "found"))
  val store = Store(items = items)
  val l: Lookup = StoreImpl(store = store)
  assertEqual(l.first("absent"), "found", "self.store.items[0] -> Some payload")
  // None arm of the same specialisation: the impl method returns the fallback
  // when `items[0]` is None, exercising the None branch of unwrapOr__String.
  val items2: List[Option[String]] = newList()
  items2.add(None)
  val store2 = Store(items = items2)
  val l2: Lookup = StoreImpl(store = store2)
  assertEqual(l2.first("missing"), "missing", "self.store.items[0] -> None -> fallback")
}

// ── Map hint-propagation path: MMapOf(_, MGenericInst(...)) arm ──────────────
//
// This exercises the `MMapOf(_, MGenericInst(_, _, valArgs))` branch in the
// codegen hint-propagation logic for `.add`.  When the map's value type is
// `Option[Int]`, the codegen must propagate the `Option[Int]` hint to the
// None argument so it constructs as `Option_None`1[Int]` rather than the
// uninstantiated form.  Without the MMapOf arm, the hint is absent and the
// isinst check for the None arm of a subsequent `match` on `mapGet(m, k)`
// silently takes the wrong branch.
test "Map[String, Option[Int]].add(None) hint-propagation: map value None roundtrips" {
  val m: Map[String, Option[Int]] = newMap()
  m.add("k", None)
  val outer: Option[Option[Int]] = mapGet(m, "k")
  val got: Option[Int] = match outer { case None -> None; case Some(v) -> v }
  match got {
    case None -> assertTrue(true, "map value None -> Option_None")
    case Some(v) -> assertTrue(false, "expected None but got Some")
  }
}

test "Map[String, Option[Int]].add(Some) and mapGet roundtrips" {
  val m: Map[String, Option[Int]] = newMap()
  m.add("x", Some(value = 42))
  val outer: Option[Option[Int]] = mapGet(m, "x")
  val got: Option[Int] = match outer { case None -> None; case Some(v) -> v }
  val v = match got { case None -> -1; case Some(n) -> n }
  assertEqualInt(v, 42, "map value Some(42) roundtrips")
}

// ── #5843: generic HOF + lambda argument whose body calls an AMBIGUOUS
//    cross-package name ─────────────────────────────────────────────────────
//
// `mapOption[T, U](o: in Option[T], f: in (T) -> U): Option[U]` is a stdlib
// generic HOF; the lambda body calls `toUpper`, a name declared BOTH by
// `Std.String` (`toUpper(String): String`) and `Std.Char`
// (`toUpper(Char): Char`) — the bridges collect every stdlib package's
// non-generic `pub func`s into one flat inference pool regardless of what
// this file imports, so both land in the former AST monomorphiser's name-keyed inference
// table.  Before the original #5843 fix the monomorphizer picked whichever
// `toUpper` happened to be collected first (an arbitrary package-iteration-
// order artefact) and specialised `mapOption` against ITS return type — e.g.
// `mapOption__String__Char` — producing an `InvalidCastException` /
// `InvalidProgramException` when the closure's real `String` return value
// hit the wrongly-typed specialisation at runtime.  #5843 fixed this by
// evicting an ambiguous cross-package name from the inference surface
// entirely — safe, but overly blunt for common code (a real regression when
// generalised further, see the former AST monomorphiser's `ambiguousFuncOverloads` doc
// comment).  Call-site overload resolution now supersedes that eviction:
// the lambda's ANNOTATED `s: String` param uniquely matches
// `Std.String.toUpper(String): String` (not `Std.Char.toUpper(Char): Char`),
// so `U` resolves to the correct `String` instead of the erased `Object`
// default — `mapOption` specialises against the RIGHT overload's return
// type and the call returns the correct (uppercased) value.
test "mapOption + lambda calling an ambiguous cross-package name (#5843)" {
  val opt: Option[String] = Some(value = "hello")
  val upper = mapOption(opt, { s: String -> toUpper(s) })
  assertTrue(isSome(upper), "mapOption(Some, toUpper) stays Some")
  assertEqual(
    unwrapOr(upper, ""),
    "HELLO",
    "mapOption uppercases via the real Std.String.toUpper, not Std.Char.toUpper"
  )

  val none: Option[String] = None
  val upperNone = mapOption(none, { s: String -> toUpper(s) })
  assertTrue(isNone(upperNone), "mapOption(None, toUpper) stays None")
}
