//! generic_extern_self_test.l — regression test for generic `@externTarget`
//! members whose *declaring type* is a generic BCL type (#3392).
//!
//! A member of a generic type cannot be referenced through an open-generic
//! TypeRef with a concrete-typed signature (ECMA-335 §II.22.25); the
//! self-hosted MSIL emitter now emits a closed `<object,…>` GENERICINST
//! TypeSpec parent with a `!0`/`!1`-encoded member signature, casts the
//! receiver to it, boxes value-type arguments, and marshals `out` arguments
//! across the erasure boundary.  Before the fix the monomorphizer dropped the
//! `@externTarget` annotation, leaving an `ldnull; ret` stub — invalid IL for a
//! `Unit` return and a silent always-`false` for `Bool` (the rate-limiter /
//! circuit-breaker no-op of #3392).
//!
//! Run by native `lyric test` (compiles in-process through the self-hosted
//! Msil.Bridge and asserts every runtime value).  Imports only `Std.*`; the
//! generic `ConcurrentDictionary`2` externs are declared inline.
//!
//!   lyric test lyric-compiler/lyric/generic_extern_self_test.l
@test_module
package Lyric.GenericExternSelfTest

import Std.Core
import Std.Testing

extern type CD[K, V] = "System.Collections.Concurrent.ConcurrentDictionary`2"

extern type Tup[A, B] = "System.Tuple`2"

// Unquoted generic type declarations (omitting backtick and arity suffix)
extern type UnquotedCD[K, V] = System.Collections.Concurrent.ConcurrentDictionary

extern type UnquotedTup[A, B] = System.Tuple

@externTarget("System.Collections.Concurrent.ConcurrentDictionary`2..ctor")
func newCD[K, V](): CD[K, V] = ()

@externTarget("System.Collections.Concurrent.ConcurrentDictionary`2.TryGetValue")
func cdGet[K, V](dict: in CD[K, V], key: in K, value: out V): Bool = ()

@externTarget("System.Collections.Concurrent.ConcurrentDictionary`2.TryAdd")
func cdAdd[K, V](dict: in CD[K, V], key: in K, value: in V): Bool = ()

@externTarget("System.Collections.Concurrent.ConcurrentDictionary`2.set_Item")
func cdSet[K, V](dict: in CD[K, V], key: in K, value: in V): Unit = ()

@externInstance
@externTarget("System.Collections.Concurrent.ConcurrentDictionary`2.GetOrAdd")
func cdGetOrAdd[K, V](dict: in CD[K, V], key: in K, valueFactory: in (K) -> V): V = ()

@externInstance
@externTarget("System.Collections.Concurrent.ConcurrentDictionary`2.AddOrUpdate")
func cdAddOrUpdate[K, V](dict: in CD[K, V], key: in K, addValue: in V, updateValueFactory: in (K, V) -> V): V = ()

@externTarget("System.Tuple`2..ctor")
func newTup[A, B](a: in A, b: in B): Tup[A, B] = ()

@externTarget("System.Tuple`2.ToString")
func tupToString[A, B](t: in Tup[A, B]): String = ()

@externTarget("System.Tuple`2..ctor")
func newUnquotedTup[A, B](a: in A, b: in B): UnquotedTup[A, B] = ()

@externTarget("System.Tuple`2.ToString")
func unquotedTupToString[A, B](t: in UnquotedTup[A, B]): String = ()

ref record Counter {
  var n: Int = 0
}

// Module-level `val` initializers exercise the zero-argument generic ctor
// extern from an init context the monomorphizer does not rewrite — the kept
// generic `newCD` must still resolve and construct a `ConcurrentDictionary<object,object>`.
val mapStr: CD[String, Counter] = newCD()

val mapInt: CD[Int, Counter] = newCD()

test "ctor + TryAdd + TryGetValue round-trips a record value (String key)" {
  val added = cdAdd(mapStr, "a", Counter(n = 7))
  assertTrue(added, "TryAdd of a fresh key succeeds")
  var got: Counter = default()
  val found = cdGet(mapStr, "a", got)
  assertTrue(found, "TryGetValue finds the added key")
  assertEqualInt(got.n, 7, "round-tripped value")
}

test "TryGetValue yields the shared reference; in-place mutation persists" {
  val _ = cdAdd(mapStr, "b", Counter(n = 0))
  var e: Counter = default()
  val f1 = cdGet(mapStr, "b", e)
  assertTrue(f1, "found b")
  e.n = e.n + 1
  // The dictionary value is a reference; mutating the fetched record mutates
  // the stored object, so a second lookup observes the increment (this is why
  // checkRateLimit / the circuit breaker need no explicit write-back).
  var e2: Counter = default()
  val f2 = cdGet(mapStr, "b", e2)
  assertTrue(f2, "found b again")
  assertEqualInt(e2.n, 1, "in-place mutation persisted (no write-back needed)")
}

test "set_Item write-back replaces the stored value" {
  val _ = cdAdd(mapStr, "c", Counter(n = 1))
  cdSet(mapStr, "c", Counter(n = 99))
  var got: Counter = default()
  val _ = cdGet(mapStr, "c", got)
  assertEqualInt(got.n, 99, "set_Item replaced the value")
}

test "non-zero-arg generic ctor: Tuple`2(T1, T2) constructs and round-trips (#3419)" {
  val t = newTup(1, "hi")
  assertEqual(tupToString(t), "(1, hi)", "Tuple(1, \"hi\").ToString()")
}

test "a generic extern's .new() takes its type arguments from the result (#10588)" {
  val t: Tup[Int, String] = Tup.new(2, "b")
  assertEqual(tupToString(t), "(2, b)", "Tuple`2(Int, String)")
}

test "value-type key (Int) is boxed at the call boundary" {
  val _ = cdAdd(mapInt, 42, Counter(n = 5))
  var got: Counter = default()
  val found = cdGet(mapInt, 42, got)
  assertTrue(found, "Int key round-trips through the boxed `!0` position")
  assertEqualInt(got.n, 5, "value found via Int key")
  var miss: Counter = default()
  assertFalse(cdGet(mapInt, 99, miss), "absent Int key returns false")
}

test "Unquoted generic Tuple constructs and round-trips correctly" {
  val t = newUnquotedTup(2, "hello")
  assertEqual(unquotedTupToString(t), "(2, hello)", "UnquotedTuple(2, \"hello\").ToString()")
}

// #6127: an UNANNOTATED local key (`val handle = handleCounter.next`) gives
// the monomorphizer nothing to infer K from, so the kept wrapper's key param
// falls back to `object` — the call site must box the raw int32 heading into
// it.  Before the fix the int32 was passed unboxed (InvalidProgramException
// at JIT time in any function calling the wrapper).
ref record Handles {
  var next: Int = 0
}

val handleCounter: Handles = Handles()

val registry: CD[Int, Counter] = newCD()

func registerCounter(n: in Int): Int {
  handleCounter.next = handleCounter.next + 1
  val handle = handleCounter.next
  val c = Counter(n = n)
  val _ = cdAdd(registry, handle, c)
  handle
}

test "unannotated Int local key boxes into the Object-fallback wrapper (#6127)" {
  val h1 = registerCounter(11)
  val h2 = registerCounter(22)
  assertEqualInt(h2, h1 + 1, "handles increment")
  var got: Counter = default()
  val found = cdGet(registry, h1, got)
  assertTrue(found, "handle key found via unannotated Int local")
  assertEqualInt(got.n, 11, "first registered value round-trips")
  var got2: Counter = default()
  assertTrue(cdGet(registry, h2, got2), "second handle found")
  assertEqualInt(got2.n, 22, "second registered value round-trips")
}

// #7807: an `@externTarget` over a generic BCL method with a `T[]` parameter
// resolves; the scorer takes any array for the method's own `T` and the
// instantiation binds it from the slice argument.
@externTarget("System.Array.Reverse")
@externStatic
func arrReverse[T](a: in slice[T]): Unit = ()

@externTarget("System.Array.IndexOf")
@externStatic
func arrIndexOf[T](a: in slice[T], x: in T): Int = 0

test "a generic BCL method over T[] binds T from an Int slice (#7807)" {
  val a = [1, 2, 3]
  arrReverse(a)
  assertEqualInt(a[0], 3, "Array.Reverse<int> reversed in place")
  assertEqualInt(arrIndexOf(a, 1), 2, "Array.IndexOf<int>")
}

test "a generic BCL method over T[] binds T from a String slice (#7807)" {
  val s = ["a", "b", "c"]
  arrReverse(s)
  assertEqual(s[0], "c", "Array.Reverse<string> reversed in place")
  assertEqualInt(arrIndexOf(s, "a"), 2, "Array.IndexOf<string>")
}

// #5800: a generic `@externTarget` wrapper whose own type parameters (`K`, `V`)
// appear in a callback parameter.  The declaring type's arguments are erased to
// `object`, so the delegate handed to the BCL must be `Func<object,object>` /
// `Func<object,object,object>` and the lambda unboxes its own arguments and
// boxes its result; before, the call-site delegate was built over the
// concrete `K`/`V` and failed with InvalidCastException.
val mapStrInt: CD[String, Int] = newCD()

val mapIntStr: CD[Int, String] = newCD()

val mapStrCounter: CD[String, Counter] = newCD()

test "GetOrAdd: Func<K,V> lambda with a reference key and a value-type result (#5800)" {
  val first = cdGetOrAdd(mapStrInt, "four", { k: String -> k.length })
  assertEqualInt(first, 4, "the factory ran and its boxed Int result came back unboxed")
  val second = cdGetOrAdd(mapStrInt, "four", { k: String -> 99 })
  assertEqualInt(second, 4, "an existing key keeps its value; the factory is not run")
}

test "GetOrAdd: Func<K,V> lambda with a value-type key and a reference result (#5800)" {
  val v = cdGetOrAdd(mapIntStr, 21, { k: Int -> toString(k * 2) })
  assertEqual(v, "42", "the boxed Int key reached the lambda as an Int")
}

test "GetOrAdd: Func<K,V> lambda returning a record (#5800)" {
  val c = cdGetOrAdd(mapStrCounter, "x", { k: String -> Counter(n = k.length + 5) })
  assertEqualInt(c.n, 6, "the record built inside the lambda came back through the erased delegate")
}

test "AddOrUpdate: Func<K,V,V> lambda over two erased positions (#5800)" {
  val added = cdAddOrUpdate(mapStrInt, "acc", 1, { k: String, previous: Int -> previous + 10 })
  assertEqualInt(added, 1, "a fresh key takes the add value")
  val updated = cdAddOrUpdate(mapStrInt, "acc", 1, { k: String, previous: Int -> previous + 10 })
  assertEqualInt(updated, 11, "an existing key runs the update factory with the boxed old value")
}

extern type HostStack[T] = "System.Collections.Generic.Stack`1"

extern type HostQueue[T] = "System.Collections.Generic.Queue`1"

record Parcel {
  weight: Int
}

@externTarget("System.Collections.Generic.Stack`1..ctor")
func newHostStack(): HostStack[Int] = ()

@externTarget("System.Collections.Generic.Queue`1..ctor")
func newHostQueue(): HostQueue[String] = ()

@externTarget("System.Collections.Generic.Stack`1.Push")
func stackPush(s: in HostStack[Int], v: in Int): Unit = ()

@externTarget("System.Collections.Generic.Stack`1.Pop")
func stackPop(s: in HostStack[Int]): Int = ()

test "a generic host alias built by an extern constructor is the closed class (#10387)" {
  val s = newHostStack()
  s.Push(5)
  stackPush(s, 6)
  assertEqualInt(stackPop(s), 6, "extern member")
  assertEqualInt(s.Peek(), 5, "host member")
  assertEqualInt(s.Count, 1, "Count")
  val q = newHostQueue()
  q.Enqueue("a")
  q.Enqueue("b")
  assertEqual(q.Dequeue(), "a", "Queue<String>")
  assertEqualInt(q.Count, 1, "Queue count")
}

test "a generic host alias built by .new() is the closed class (#10387)" {
  val s: HostStack[Int] = HostStack.new()
  s.Push(4)
  stackPush(s, 3)
  assertEqualInt(stackPop(s), 3, "extern member")
  assertEqualInt(s.Pop(), 4, "host member")
  val r: HostStack[Parcel] = HostStack.new()
  r.Push(Parcel(weight = 9))
  assertEqualInt(r.Pop().weight, 9, "a record element")
}

test "an out value of a closed generic host class is written directly, a default on a miss (#10387)" {
  val d: CD[String, Int] = newCD()
  assertTrue(cdAdd(d, "a", 7), "add")
  var found = 0
  assertTrue(cdGet(d, "a", found), "present key")
  assertEqualInt(found, 7, "value")
  var missing = 5
  assertFalse(cdGet(d, "zz", missing), "absent key")
  assertEqualInt(missing, 0, "default(Int)")
}
