//! slice_prims_jvm_self_test.l - a slice of every scalar element type on the JVM (D1524, #10187).
//!
//! D1521 made a `slice[Byte]` a `byte[]`; D1524 does the same for every scalar: `slice[Int]` and `slice[UInt]` are `int[]`, `slice[Long]`
//! and `slice[ULong]` `long[]`, `slice[Double]` `double[]`, `slice[Float]` `float[]`, `slice[Bool]` `boolean[]` and `slice[Char]` `char[]`,
//! while every other slice stays an `Object[]` of boxed elements and generic code is erased (a `slice[T]` slot is an `Object` that is
//! either at run time).  A missed boundary is a `ClassCastException` or a wrong value, so each element type here meets the builtins and
//! each way a slice meets generic code: a generic function's parameter and result, a generic record field and union payload, a closure
//! capture and a lambda over `slice[T]`, a generic interface implemented at the element type, async results and `Task`, and `List`,
//! `Option` and `Result` holding slices.  Values are compared through `toString`, so an unsigned value above the signed range and a
//! `Char` are checked on their own terms.  The same file runs on dotnet, where a slice is one representation, so a difference is a parity
//! bug.  The `Byte` cases are `slice_byte_jvm_self_test.l`; the host crossings are `slice_prims_host_jvm_self_test.l`.
//!
//! One template instantiated for each element type; the generic helpers at the top are shared.
//!
//!   lyric test --target dotnet lyric-compiler/jvm/slice_prims_jvm_self_test.l
//!   lyric test --target jvm    lyric-compiler/jvm/slice_prims_jvm_self_test.l
@test_module
package Jvm.SlicePrimsJvmSelfTest

import Std.Core
import Std.Testing
import Std.Collections

// A generic function over slice[T]: the parameter and the result cross the erased boundary.
func echo[T](xs: in slice[T]): slice[T] = xs

func firstOr[T](xs: in slice[T], d: in T): T {
  if xs.length == 0 {
    d
  } else {
    xs[0]
  }
}

func lastOf[T](xs: in slice[T]): T = xs[xs.length - 1]

func grow[T](xs: in slice[T], x: in T): slice[T] = xs.append(x)

func joinTwo[T](xs: in slice[T], ys: in slice[T]): slice[T] = xs.concat(ys)

func middle[T](xs: in slice[T]): slice[T] = xs.slice(1, xs.length)

func countAll[T](xs: in slice[T]): Int {
  var n = 0
  for _ in xs {
    n = n + 1
  }
  n
}

func listOf[T](xs: in slice[T]): List[T] = xs.toList()

record Wrap[T] {
  cells: slice[T]
}

func wrapCount[T](w: in Wrap[T]): Int = w.cells.length

func wrapHead[T](w: in Wrap[T]): T = w.cells[0]

func wrapAll[T](w: in Wrap[T]): slice[T] = w.cells

union Maybe[T] {
  case Has(items: slice[T])
  case Nothing
}

func countOf[T](m: in Maybe[T]): Int {
  match m {
    case Has(items) -> items.length
    case Nothing -> 0
  }
}

func applyTo[T](f: (slice[T]) -> Int, xs: in slice[T]): Int = f(xs)

interface Sink[T] {
  func put(self: in Self, xs: in slice[T]): Int
  func get(self: in Self): slice[T]
}

func showAll[T](xs: in slice[T]): String {
  var s = ""
  for x in xs {
    s = s + toString(x) + ";"
  }
  s
}

// ---- Int ----
func mkInt(): slice[Int] {
  val xs: slice[Int] = [5, 2147483647, (0 - 1)]
  xs
}

func showInt(xs: in slice[Int]): String {
  var s = ""
  for x in xs {
    s = s + toString(x) + ";"
  }
  s
}

test "Int: literal, index, length, for loop and the builtins" {
  val xs = mkInt()
  assertEqualInt(xs.length, 3, "length")
  assertEqual(toString(xs[0]), "5", "index 0")
  assertEqual(toString(xs[1]), "2147483647", "index 1")
  assertEqual(toString(xs[2]), "-1", "index 2")
  assertEqual(showInt(xs), "5;2147483647;-1;", "for loop")
  val more = xs.append(5)
  assertEqualInt(more.length, 4, "append length")
  assertEqual(toString(more[3]), "5", "append element")
  assertEqualInt(xs.length, 3, "append does not change its source")
  val both = xs.concat(more)
  assertEqualInt(both.length, 7, "concat length")
  assertEqual(toString(both[6]), "5", "concat tail")
  assertEqual(toString(both[1]), "2147483647", "concat head")
  val mid = both.slice(1, 4)
  assertEqualInt(mid.length, 3, "slice(a, b) length")
  assertEqual(showInt(mid), "2147483647;-1;5;", "slice(a, b)")
  val xl = xs.toList()
  assertEqualInt(xl.count, 3, "toList count")
  assertEqual(toString(xl[1]), "2147483647", "toList element")
  val back = xl.toArray()
  assertEqualInt(back.length, 3, "List.toArray length")
  assertEqual(showInt(back), "5;2147483647;-1;", "List.toArray contents")
  val arr: array[3, Int] = [5, 2147483647, (0 - 1)]
  val fromArr = arr.toSlice()
  assertEqual(showInt(fromArr), "5;2147483647;-1;", "array.toSlice")
  val ident = xs.toArray()
  assertEqual(showInt(ident), "5;2147483647;-1;", "slice.toArray")
}

test "Int: a slice is equal to itself and an empty one has no elements" {
  val xs = mkInt()
  assertTrue(xs == xs, "same slice")
  val none: slice[Int] = []
  assertEqualInt(none.length, 0, "empty literal")
  assertEqual(showInt(none), "", "empty loop")
  assertEqualInt(none.append(2147483647).length, 1, "append to empty")
}

test "Int: passed to and returned from a generic function" {
  val e = echo(mkInt())
  assertEqualInt(e.length, 3, "echoed length")
  assertEqual(toString(e[2]), "-1", "echoed element")
  assertEqual(toString(firstOr(mkInt(), 2147483647)), "5", "first element through slice[T]")
  assertEqual(toString(lastOf(mkInt())), "-1", "last element through slice[T]")
  val none: slice[Int] = []
  assertEqual(toString(firstOr(none, 2147483647)), "2147483647", "default through slice[T]")
  val g = grow(mkInt(), 2147483647)
  assertEqualInt(g.length, 4, "grown length")
  assertEqual(toString(g[3]), "2147483647", "grown tail")
  assertEqual(showInt(joinTwo(mkInt(), mkInt())), "5;2147483647;-1;5;2147483647;-1;", "concat through slice[T]")
  assertEqual(showInt(middle(mkInt())), "2147483647;-1;", "slice through slice[T]")
  assertEqualInt(countAll(mkInt()), 3, "for loop through slice[T]")
  assertEqual(toString(listOf(mkInt())[2]), "-1", "toList through slice[T]")
  assertEqual(showAll(mkInt()), "5;2147483647;-1;", "show through slice[T]")
}

test "Int: a generic record field and a generic union payload of type slice[T]" {
  val w = Wrap(cells = mkInt())
  assertEqualInt(wrapCount(w), 3, "generic function over the field")
  assertEqual(toString(wrapHead(w)), "5", "generic function reading an element")
  assertEqual(toString(w.cells[2]), "-1", "closed read of the field")
  assertEqualInt(wrapAll(w).length, 3, "generic function returning the field")
  assertEqual(showInt(wrapAll(w)), "5;2147483647;-1;", "the field's elements")
  assertEqualInt(countOf(Has(items = mkInt())), 3, "union payload")
  assertEqualInt(countOf[Int](Nothing), 0, "the other case")
  match Has(items = mkInt()) {
    case Has(items) -> assertEqual(toString(items[1]), "2147483647", "union payload element")
    case Nothing -> assertTrue(false, "union payload missing")
  }
}

test "Int: a closure capturing a slice and a lambda over slice[T]" {
  val xs = mkInt()
  val capture = { n: Int -> xs.length + n }
  assertEqualInt(capture(1), 4, "captured slice")
  val pick = { i: Int -> toString(xs[i]) }
  assertEqual(pick(2), "-1", "captured element")
  assertEqualInt(applyTo({ s: slice[Int] -> s.length }, xs), 3, "lambda taking the slice through slice[T]")
}

record BoxInt {
  data: slice[Int]
}

impl Sink[Int] for BoxInt {
  func put(self: in BoxInt, xs: in slice[Int]): Int = xs.length + data.length
  func get(self: in BoxInt): slice[Int] = data
}

func putViaInt(s: in Sink[Int], xs: in slice[Int]): Int = s.put(xs)

func getViaInt(s: in Sink[Int]): slice[Int] = s.get()

test "Int: an impl of a generic interface takes and returns slice[T]" {
  val s = BoxInt(data = mkInt())
  assertEqualInt(s.put(mkInt()), 6, "direct call")
  assertEqualInt(putViaInt(s, mkInt()), 6, "through the interface")
  assertEqualInt(getViaInt(s).length, 3, "result through the interface")
  assertEqual(toString(getViaInt(s)[2]), "-1", "element of the result")
  assertEqual(toString(s.data[0]), "5", "the record's own field")
}

async func makeAsyncInt(n: in Int): slice[Int] {
  var xs: slice[Int] = []
  var i = 0
  while i < n {
    xs = xs.append(2147483647)
    i = i + 1
  }
  return xs
}

async func lenAsyncInt(xs: in slice[Int]): Int {
  return xs.length
}

test "Int: an async result and argument, and a spawned task" {
  val xs = await makeAsyncInt(4)
  assertEqualInt(xs.length, 4, "async result")
  assertEqual(toString(xs[3]), "2147483647", "async element")
  assertEqualInt(await lenAsyncInt(xs), 4, "async argument")
  scope {
    val t = spawn makeAsyncInt(3)
    val u = spawn lenAsyncInt(xs)
    val got = await t
    assertEqualInt(got.length, 3, "Task[slice[T]] result")
    assertEqualInt(await u, 4, "spawned argument")
  }
}

test "Int: List, Option and Result holding slices keep the array" {
  val lst: List[slice[Int]] = newList()
  lst.add(mkInt())
  lst.add(mkInt().append(2147483647))
  assertEqualInt(lst[1].length, 4, "List element")
  assertEqual(showInt(lst[0]), "5;2147483647;-1;", "List element contents")
  val o: Option[slice[Int]] = Some(value = mkInt())
  match o {
    case Some(v) -> assertEqual(toString(v[2]), "-1", "Option payload")
    case None -> assertTrue(false, "Option payload missing")
  }
  val r: Result[slice[Int], String] = Ok(value = mkInt())
  match r {
    case Ok(v) -> assertEqualInt(v.length, 3, "Result payload")
    case Err(_) -> assertTrue(false, "Result payload missing")
  }
}

// ---- UInt ----
func mkUInt(): slice[UInt] {
  val xs: slice[UInt] = [1u32, 4000000000u32, 7u32]
  xs
}

func showUInt(xs: in slice[UInt]): String {
  var s = ""
  for x in xs {
    s = s + toString(x) + ";"
  }
  s
}

test "UInt: literal, index, length, for loop and the builtins" {
  val xs = mkUInt()
  assertEqualInt(xs.length, 3, "length")
  assertEqual(toString(xs[0]), "1", "index 0")
  assertEqual(toString(xs[1]), "4000000000", "index 1")
  assertEqual(toString(xs[2]), "7", "index 2")
  assertEqual(showUInt(xs), "1;4000000000;7;", "for loop")
  val more = xs.append(1u32)
  assertEqualInt(more.length, 4, "append length")
  assertEqual(toString(more[3]), "1", "append element")
  assertEqualInt(xs.length, 3, "append does not change its source")
  val both = xs.concat(more)
  assertEqualInt(both.length, 7, "concat length")
  assertEqual(toString(both[6]), "1", "concat tail")
  assertEqual(toString(both[1]), "4000000000", "concat head")
  val mid = both.slice(1, 4)
  assertEqualInt(mid.length, 3, "slice(a, b) length")
  assertEqual(showUInt(mid), "4000000000;7;1;", "slice(a, b)")
  val xl = xs.toList()
  assertEqualInt(xl.count, 3, "toList count")
  assertEqual(toString(xl[1]), "4000000000", "toList element")
  val back = xl.toArray()
  assertEqualInt(back.length, 3, "List.toArray length")
  assertEqual(showUInt(back), "1;4000000000;7;", "List.toArray contents")
  val arr: array[3, UInt] = [1u32, 4000000000u32, 7u32]
  val fromArr = arr.toSlice()
  assertEqual(showUInt(fromArr), "1;4000000000;7;", "array.toSlice")
  val ident = xs.toArray()
  assertEqual(showUInt(ident), "1;4000000000;7;", "slice.toArray")
}

test "UInt: a slice is equal to itself and an empty one has no elements" {
  val xs = mkUInt()
  assertTrue(xs == xs, "same slice")
  val none: slice[UInt] = []
  assertEqualInt(none.length, 0, "empty literal")
  assertEqual(showUInt(none), "", "empty loop")
  assertEqualInt(none.append(4000000000u32).length, 1, "append to empty")
}

test "UInt: passed to and returned from a generic function" {
  val e = echo(mkUInt())
  assertEqualInt(e.length, 3, "echoed length")
  assertEqual(toString(e[2]), "7", "echoed element")
  assertEqual(toString(firstOr(mkUInt(), 4000000000u32)), "1", "first element through slice[T]")
  assertEqual(toString(lastOf(mkUInt())), "7", "last element through slice[T]")
  val none: slice[UInt] = []
  assertEqual(toString(firstOr(none, 4000000000u32)), "4000000000", "default through slice[T]")
  val g = grow(mkUInt(), 4000000000u32)
  assertEqualInt(g.length, 4, "grown length")
  assertEqual(toString(g[3]), "4000000000", "grown tail")
  assertEqual(showUInt(joinTwo(mkUInt(), mkUInt())), "1;4000000000;7;1;4000000000;7;", "concat through slice[T]")
  assertEqual(showUInt(middle(mkUInt())), "4000000000;7;", "slice through slice[T]")
  assertEqualInt(countAll(mkUInt()), 3, "for loop through slice[T]")
  assertEqual(toString(listOf(mkUInt())[2]), "7", "toList through slice[T]")
  assertEqual(showAll(mkUInt()), "1;4000000000;7;", "show through slice[T]")
}

test "UInt: a generic record field and a generic union payload of type slice[T]" {
  val w = Wrap(cells = mkUInt())
  assertEqualInt(wrapCount(w), 3, "generic function over the field")
  assertEqual(toString(wrapHead(w)), "1", "generic function reading an element")
  assertEqual(toString(w.cells[2]), "7", "closed read of the field")
  assertEqualInt(wrapAll(w).length, 3, "generic function returning the field")
  assertEqual(showUInt(wrapAll(w)), "1;4000000000;7;", "the field's elements")
  assertEqualInt(countOf(Has(items = mkUInt())), 3, "union payload")
  assertEqualInt(countOf[UInt](Nothing), 0, "the other case")
  match Has(items = mkUInt()) {
    case Has(items) -> assertEqual(toString(items[1]), "4000000000", "union payload element")
    case Nothing -> assertTrue(false, "union payload missing")
  }
}

test "UInt: a closure capturing a slice and a lambda over slice[T]" {
  val xs = mkUInt()
  val capture = { n: Int -> xs.length + n }
  assertEqualInt(capture(1), 4, "captured slice")
  val pick = { i: Int -> toString(xs[i]) }
  assertEqual(pick(2), "7", "captured element")
  assertEqualInt(applyTo({ s: slice[UInt] -> s.length }, xs), 3, "lambda taking the slice through slice[T]")
}

record BoxUInt {
  data: slice[UInt]
}

impl Sink[UInt] for BoxUInt {
  func put(self: in BoxUInt, xs: in slice[UInt]): Int = xs.length + data.length
  func get(self: in BoxUInt): slice[UInt] = data
}

func putViaUInt(s: in Sink[UInt], xs: in slice[UInt]): Int = s.put(xs)

func getViaUInt(s: in Sink[UInt]): slice[UInt] = s.get()

test "UInt: an impl of a generic interface takes and returns slice[T]" {
  val s = BoxUInt(data = mkUInt())
  assertEqualInt(s.put(mkUInt()), 6, "direct call")
  assertEqualInt(putViaUInt(s, mkUInt()), 6, "through the interface")
  assertEqualInt(getViaUInt(s).length, 3, "result through the interface")
  assertEqual(toString(getViaUInt(s)[2]), "7", "element of the result")
  assertEqual(toString(s.data[0]), "1", "the record's own field")
}

async func makeAsyncUInt(n: in Int): slice[UInt] {
  var xs: slice[UInt] = []
  var i = 0
  while i < n {
    xs = xs.append(4000000000u32)
    i = i + 1
  }
  return xs
}

async func lenAsyncUInt(xs: in slice[UInt]): Int {
  return xs.length
}

test "UInt: an async result and argument, and a spawned task" {
  val xs = await makeAsyncUInt(4)
  assertEqualInt(xs.length, 4, "async result")
  assertEqual(toString(xs[3]), "4000000000", "async element")
  assertEqualInt(await lenAsyncUInt(xs), 4, "async argument")
  scope {
    val t = spawn makeAsyncUInt(3)
    val u = spawn lenAsyncUInt(xs)
    val got = await t
    assertEqualInt(got.length, 3, "Task[slice[T]] result")
    assertEqualInt(await u, 4, "spawned argument")
  }
}

test "UInt: List, Option and Result holding slices keep the array" {
  val lst: List[slice[UInt]] = newList()
  lst.add(mkUInt())
  lst.add(mkUInt().append(4000000000u32))
  assertEqualInt(lst[1].length, 4, "List element")
  assertEqual(showUInt(lst[0]), "1;4000000000;7;", "List element contents")
  val o: Option[slice[UInt]] = Some(value = mkUInt())
  match o {
    case Some(v) -> assertEqual(toString(v[2]), "7", "Option payload")
    case None -> assertTrue(false, "Option payload missing")
  }
  val r: Result[slice[UInt], String] = Ok(value = mkUInt())
  match r {
    case Ok(v) -> assertEqualInt(v.length, 3, "Result payload")
    case Err(_) -> assertTrue(false, "Result payload missing")
  }
}

// ---- Long ----
func mkLong(): slice[Long] {
  val xs: slice[Long] = [5i64, 9000000000i64, (0i64 - 1i64)]
  xs
}

func showLong(xs: in slice[Long]): String {
  var s = ""
  for x in xs {
    s = s + toString(x) + ";"
  }
  s
}

test "Long: literal, index, length, for loop and the builtins" {
  val xs = mkLong()
  assertEqualInt(xs.length, 3, "length")
  assertEqual(toString(xs[0]), "5", "index 0")
  assertEqual(toString(xs[1]), "9000000000", "index 1")
  assertEqual(toString(xs[2]), "-1", "index 2")
  assertEqual(showLong(xs), "5;9000000000;-1;", "for loop")
  val more = xs.append(5i64)
  assertEqualInt(more.length, 4, "append length")
  assertEqual(toString(more[3]), "5", "append element")
  assertEqualInt(xs.length, 3, "append does not change its source")
  val both = xs.concat(more)
  assertEqualInt(both.length, 7, "concat length")
  assertEqual(toString(both[6]), "5", "concat tail")
  assertEqual(toString(both[1]), "9000000000", "concat head")
  val mid = both.slice(1, 4)
  assertEqualInt(mid.length, 3, "slice(a, b) length")
  assertEqual(showLong(mid), "9000000000;-1;5;", "slice(a, b)")
  val xl = xs.toList()
  assertEqualInt(xl.count, 3, "toList count")
  assertEqual(toString(xl[1]), "9000000000", "toList element")
  val back = xl.toArray()
  assertEqualInt(back.length, 3, "List.toArray length")
  assertEqual(showLong(back), "5;9000000000;-1;", "List.toArray contents")
  val arr: array[3, Long] = [5i64, 9000000000i64, (0i64 - 1i64)]
  val fromArr = arr.toSlice()
  assertEqual(showLong(fromArr), "5;9000000000;-1;", "array.toSlice")
  val ident = xs.toArray()
  assertEqual(showLong(ident), "5;9000000000;-1;", "slice.toArray")
}

test "Long: a slice is equal to itself and an empty one has no elements" {
  val xs = mkLong()
  assertTrue(xs == xs, "same slice")
  val none: slice[Long] = []
  assertEqualInt(none.length, 0, "empty literal")
  assertEqual(showLong(none), "", "empty loop")
  assertEqualInt(none.append(9000000000i64).length, 1, "append to empty")
}

test "Long: passed to and returned from a generic function" {
  val e = echo(mkLong())
  assertEqualInt(e.length, 3, "echoed length")
  assertEqual(toString(e[2]), "-1", "echoed element")
  assertEqual(toString(firstOr(mkLong(), 9000000000i64)), "5", "first element through slice[T]")
  assertEqual(toString(lastOf(mkLong())), "-1", "last element through slice[T]")
  val none: slice[Long] = []
  assertEqual(toString(firstOr(none, 9000000000i64)), "9000000000", "default through slice[T]")
  val g = grow(mkLong(), 9000000000i64)
  assertEqualInt(g.length, 4, "grown length")
  assertEqual(toString(g[3]), "9000000000", "grown tail")
  assertEqual(showLong(joinTwo(mkLong(), mkLong())), "5;9000000000;-1;5;9000000000;-1;", "concat through slice[T]")
  assertEqual(showLong(middle(mkLong())), "9000000000;-1;", "slice through slice[T]")
  assertEqualInt(countAll(mkLong()), 3, "for loop through slice[T]")
  assertEqual(toString(listOf(mkLong())[2]), "-1", "toList through slice[T]")
  assertEqual(showAll(mkLong()), "5;9000000000;-1;", "show through slice[T]")
}

test "Long: a generic record field and a generic union payload of type slice[T]" {
  val w = Wrap(cells = mkLong())
  assertEqualInt(wrapCount(w), 3, "generic function over the field")
  assertEqual(toString(wrapHead(w)), "5", "generic function reading an element")
  assertEqual(toString(w.cells[2]), "-1", "closed read of the field")
  assertEqualInt(wrapAll(w).length, 3, "generic function returning the field")
  assertEqual(showLong(wrapAll(w)), "5;9000000000;-1;", "the field's elements")
  assertEqualInt(countOf(Has(items = mkLong())), 3, "union payload")
  assertEqualInt(countOf[Long](Nothing), 0, "the other case")
  match Has(items = mkLong()) {
    case Has(items) -> assertEqual(toString(items[1]), "9000000000", "union payload element")
    case Nothing -> assertTrue(false, "union payload missing")
  }
}

test "Long: a closure capturing a slice and a lambda over slice[T]" {
  val xs = mkLong()
  val capture = { n: Int -> xs.length + n }
  assertEqualInt(capture(1), 4, "captured slice")
  val pick = { i: Int -> toString(xs[i]) }
  assertEqual(pick(2), "-1", "captured element")
  assertEqualInt(applyTo({ s: slice[Long] -> s.length }, xs), 3, "lambda taking the slice through slice[T]")
}

record BoxLong {
  data: slice[Long]
}

impl Sink[Long] for BoxLong {
  func put(self: in BoxLong, xs: in slice[Long]): Int = xs.length + data.length
  func get(self: in BoxLong): slice[Long] = data
}

func putViaLong(s: in Sink[Long], xs: in slice[Long]): Int = s.put(xs)

func getViaLong(s: in Sink[Long]): slice[Long] = s.get()

test "Long: an impl of a generic interface takes and returns slice[T]" {
  val s = BoxLong(data = mkLong())
  assertEqualInt(s.put(mkLong()), 6, "direct call")
  assertEqualInt(putViaLong(s, mkLong()), 6, "through the interface")
  assertEqualInt(getViaLong(s).length, 3, "result through the interface")
  assertEqual(toString(getViaLong(s)[2]), "-1", "element of the result")
  assertEqual(toString(s.data[0]), "5", "the record's own field")
}

async func makeAsyncLong(n: in Int): slice[Long] {
  var xs: slice[Long] = []
  var i = 0
  while i < n {
    xs = xs.append(9000000000i64)
    i = i + 1
  }
  return xs
}

async func lenAsyncLong(xs: in slice[Long]): Int {
  return xs.length
}

test "Long: an async result and argument, and a spawned task" {
  val xs = await makeAsyncLong(4)
  assertEqualInt(xs.length, 4, "async result")
  assertEqual(toString(xs[3]), "9000000000", "async element")
  assertEqualInt(await lenAsyncLong(xs), 4, "async argument")
  scope {
    val t = spawn makeAsyncLong(3)
    val u = spawn lenAsyncLong(xs)
    val got = await t
    assertEqualInt(got.length, 3, "Task[slice[T]] result")
    assertEqualInt(await u, 4, "spawned argument")
  }
}

test "Long: List, Option and Result holding slices keep the array" {
  val lst: List[slice[Long]] = newList()
  lst.add(mkLong())
  lst.add(mkLong().append(9000000000i64))
  assertEqualInt(lst[1].length, 4, "List element")
  assertEqual(showLong(lst[0]), "5;9000000000;-1;", "List element contents")
  val o: Option[slice[Long]] = Some(value = mkLong())
  match o {
    case Some(v) -> assertEqual(toString(v[2]), "-1", "Option payload")
    case None -> assertTrue(false, "Option payload missing")
  }
  val r: Result[slice[Long], String] = Ok(value = mkLong())
  match r {
    case Ok(v) -> assertEqualInt(v.length, 3, "Result payload")
    case Err(_) -> assertTrue(false, "Result payload missing")
  }
}

// ---- ULong ----
func mkULong(): slice[ULong] {
  val xs: slice[ULong] = [1u64, 18446744073709551615u64, 3u64]
  xs
}

func showULong(xs: in slice[ULong]): String {
  var s = ""
  for x in xs {
    s = s + toString(x) + ";"
  }
  s
}

test "ULong: literal, index, length, for loop and the builtins" {
  val xs = mkULong()
  assertEqualInt(xs.length, 3, "length")
  assertEqual(toString(xs[0]), "1", "index 0")
  assertEqual(toString(xs[1]), "18446744073709551615", "index 1")
  assertEqual(toString(xs[2]), "3", "index 2")
  assertEqual(showULong(xs), "1;18446744073709551615;3;", "for loop")
  val more = xs.append(1u64)
  assertEqualInt(more.length, 4, "append length")
  assertEqual(toString(more[3]), "1", "append element")
  assertEqualInt(xs.length, 3, "append does not change its source")
  val both = xs.concat(more)
  assertEqualInt(both.length, 7, "concat length")
  assertEqual(toString(both[6]), "1", "concat tail")
  assertEqual(toString(both[1]), "18446744073709551615", "concat head")
  val mid = both.slice(1, 4)
  assertEqualInt(mid.length, 3, "slice(a, b) length")
  assertEqual(showULong(mid), "18446744073709551615;3;1;", "slice(a, b)")
  val xl = xs.toList()
  assertEqualInt(xl.count, 3, "toList count")
  assertEqual(toString(xl[1]), "18446744073709551615", "toList element")
  val back = xl.toArray()
  assertEqualInt(back.length, 3, "List.toArray length")
  assertEqual(showULong(back), "1;18446744073709551615;3;", "List.toArray contents")
  val arr: array[3, ULong] = [1u64, 18446744073709551615u64, 3u64]
  val fromArr = arr.toSlice()
  assertEqual(showULong(fromArr), "1;18446744073709551615;3;", "array.toSlice")
  val ident = xs.toArray()
  assertEqual(showULong(ident), "1;18446744073709551615;3;", "slice.toArray")
}

test "ULong: a slice is equal to itself and an empty one has no elements" {
  val xs = mkULong()
  assertTrue(xs == xs, "same slice")
  val none: slice[ULong] = []
  assertEqualInt(none.length, 0, "empty literal")
  assertEqual(showULong(none), "", "empty loop")
  assertEqualInt(none.append(18446744073709551615u64).length, 1, "append to empty")
}

test "ULong: passed to and returned from a generic function" {
  val e = echo(mkULong())
  assertEqualInt(e.length, 3, "echoed length")
  assertEqual(toString(e[2]), "3", "echoed element")
  assertEqual(toString(firstOr(mkULong(), 18446744073709551615u64)), "1", "first element through slice[T]")
  assertEqual(toString(lastOf(mkULong())), "3", "last element through slice[T]")
  val none: slice[ULong] = []
  assertEqual(toString(firstOr(none, 18446744073709551615u64)), "18446744073709551615", "default through slice[T]")
  val g = grow(mkULong(), 18446744073709551615u64)
  assertEqualInt(g.length, 4, "grown length")
  assertEqual(toString(g[3]), "18446744073709551615", "grown tail")
  assertEqual(
    showULong(joinTwo(mkULong(), mkULong())),
    "1;18446744073709551615;3;1;18446744073709551615;3;",
    "concat through slice[T]"
  )
  assertEqual(showULong(middle(mkULong())), "18446744073709551615;3;", "slice through slice[T]")
  assertEqualInt(countAll(mkULong()), 3, "for loop through slice[T]")
  assertEqual(toString(listOf(mkULong())[2]), "3", "toList through slice[T]")
  assertEqual(showAll(mkULong()), "1;18446744073709551615;3;", "show through slice[T]")
}

test "ULong: a generic record field and a generic union payload of type slice[T]" {
  val w = Wrap(cells = mkULong())
  assertEqualInt(wrapCount(w), 3, "generic function over the field")
  assertEqual(toString(wrapHead(w)), "1", "generic function reading an element")
  assertEqual(toString(w.cells[2]), "3", "closed read of the field")
  assertEqualInt(wrapAll(w).length, 3, "generic function returning the field")
  assertEqual(showULong(wrapAll(w)), "1;18446744073709551615;3;", "the field's elements")
  assertEqualInt(countOf(Has(items = mkULong())), 3, "union payload")
  assertEqualInt(countOf[ULong](Nothing), 0, "the other case")
  match Has(items = mkULong()) {
    case Has(items) -> assertEqual(toString(items[1]), "18446744073709551615", "union payload element")
    case Nothing -> assertTrue(false, "union payload missing")
  }
}

test "ULong: a closure capturing a slice and a lambda over slice[T]" {
  val xs = mkULong()
  val capture = { n: Int -> xs.length + n }
  assertEqualInt(capture(1), 4, "captured slice")
  val pick = { i: Int -> toString(xs[i]) }
  assertEqual(pick(2), "3", "captured element")
  assertEqualInt(applyTo({ s: slice[ULong] -> s.length }, xs), 3, "lambda taking the slice through slice[T]")
}

record BoxULong {
  data: slice[ULong]
}

impl Sink[ULong] for BoxULong {
  func put(self: in BoxULong, xs: in slice[ULong]): Int = xs.length + data.length
  func get(self: in BoxULong): slice[ULong] = data
}

func putViaULong(s: in Sink[ULong], xs: in slice[ULong]): Int = s.put(xs)

func getViaULong(s: in Sink[ULong]): slice[ULong] = s.get()

test "ULong: an impl of a generic interface takes and returns slice[T]" {
  val s = BoxULong(data = mkULong())
  assertEqualInt(s.put(mkULong()), 6, "direct call")
  assertEqualInt(putViaULong(s, mkULong()), 6, "through the interface")
  assertEqualInt(getViaULong(s).length, 3, "result through the interface")
  assertEqual(toString(getViaULong(s)[2]), "3", "element of the result")
  assertEqual(toString(s.data[0]), "1", "the record's own field")
}

async func makeAsyncULong(n: in Int): slice[ULong] {
  var xs: slice[ULong] = []
  var i = 0
  while i < n {
    xs = xs.append(18446744073709551615u64)
    i = i + 1
  }
  return xs
}

async func lenAsyncULong(xs: in slice[ULong]): Int {
  return xs.length
}

test "ULong: an async result and argument, and a spawned task" {
  val xs = await makeAsyncULong(4)
  assertEqualInt(xs.length, 4, "async result")
  assertEqual(toString(xs[3]), "18446744073709551615", "async element")
  assertEqualInt(await lenAsyncULong(xs), 4, "async argument")
  scope {
    val t = spawn makeAsyncULong(3)
    val u = spawn lenAsyncULong(xs)
    val got = await t
    assertEqualInt(got.length, 3, "Task[slice[T]] result")
    assertEqualInt(await u, 4, "spawned argument")
  }
}

test "ULong: List, Option and Result holding slices keep the array" {
  val lst: List[slice[ULong]] = newList()
  lst.add(mkULong())
  lst.add(mkULong().append(18446744073709551615u64))
  assertEqualInt(lst[1].length, 4, "List element")
  assertEqual(showULong(lst[0]), "1;18446744073709551615;3;", "List element contents")
  val o: Option[slice[ULong]] = Some(value = mkULong())
  match o {
    case Some(v) -> assertEqual(toString(v[2]), "3", "Option payload")
    case None -> assertTrue(false, "Option payload missing")
  }
  val r: Result[slice[ULong], String] = Ok(value = mkULong())
  match r {
    case Ok(v) -> assertEqualInt(v.length, 3, "Result payload")
    case Err(_) -> assertTrue(false, "Result payload missing")
  }
}

// ---- Double ----
func mkDouble(): slice[Double] {
  val xs: slice[Double] = [1.5, 2.25, 0.5]
  xs
}

func showDouble(xs: in slice[Double]): String {
  var s = ""
  for x in xs {
    s = s + toString(x) + ";"
  }
  s
}

test "Double: literal, index, length, for loop and the builtins" {
  val xs = mkDouble()
  assertEqualInt(xs.length, 3, "length")
  assertEqual(toString(xs[0]), "1.5", "index 0")
  assertEqual(toString(xs[1]), "2.25", "index 1")
  assertEqual(toString(xs[2]), "0.5", "index 2")
  assertEqual(showDouble(xs), "1.5;2.25;0.5;", "for loop")
  val more = xs.append(1.5)
  assertEqualInt(more.length, 4, "append length")
  assertEqual(toString(more[3]), "1.5", "append element")
  assertEqualInt(xs.length, 3, "append does not change its source")
  val both = xs.concat(more)
  assertEqualInt(both.length, 7, "concat length")
  assertEqual(toString(both[6]), "1.5", "concat tail")
  assertEqual(toString(both[1]), "2.25", "concat head")
  val mid = both.slice(1, 4)
  assertEqualInt(mid.length, 3, "slice(a, b) length")
  assertEqual(showDouble(mid), "2.25;0.5;1.5;", "slice(a, b)")
  val xl = xs.toList()
  assertEqualInt(xl.count, 3, "toList count")
  assertEqual(toString(xl[1]), "2.25", "toList element")
  val back = xl.toArray()
  assertEqualInt(back.length, 3, "List.toArray length")
  assertEqual(showDouble(back), "1.5;2.25;0.5;", "List.toArray contents")
  val arr: array[3, Double] = [1.5, 2.25, 0.5]
  val fromArr = arr.toSlice()
  assertEqual(showDouble(fromArr), "1.5;2.25;0.5;", "array.toSlice")
  val ident = xs.toArray()
  assertEqual(showDouble(ident), "1.5;2.25;0.5;", "slice.toArray")
}

test "Double: a slice is equal to itself and an empty one has no elements" {
  val xs = mkDouble()
  assertTrue(xs == xs, "same slice")
  val none: slice[Double] = []
  assertEqualInt(none.length, 0, "empty literal")
  assertEqual(showDouble(none), "", "empty loop")
  assertEqualInt(none.append(2.25).length, 1, "append to empty")
}

test "Double: passed to and returned from a generic function" {
  val e = echo(mkDouble())
  assertEqualInt(e.length, 3, "echoed length")
  assertEqual(toString(e[2]), "0.5", "echoed element")
  assertEqual(toString(firstOr(mkDouble(), 2.25)), "1.5", "first element through slice[T]")
  assertEqual(toString(lastOf(mkDouble())), "0.5", "last element through slice[T]")
  val none: slice[Double] = []
  assertEqual(toString(firstOr(none, 2.25)), "2.25", "default through slice[T]")
  val g = grow(mkDouble(), 2.25)
  assertEqualInt(g.length, 4, "grown length")
  assertEqual(toString(g[3]), "2.25", "grown tail")
  assertEqual(showDouble(joinTwo(mkDouble(), mkDouble())), "1.5;2.25;0.5;1.5;2.25;0.5;", "concat through slice[T]")
  assertEqual(showDouble(middle(mkDouble())), "2.25;0.5;", "slice through slice[T]")
  assertEqualInt(countAll(mkDouble()), 3, "for loop through slice[T]")
  assertEqual(toString(listOf(mkDouble())[2]), "0.5", "toList through slice[T]")
  assertEqual(showAll(mkDouble()), "1.5;2.25;0.5;", "show through slice[T]")
}

test "Double: a generic record field and a generic union payload of type slice[T]" {
  val w = Wrap(cells = mkDouble())
  assertEqualInt(wrapCount(w), 3, "generic function over the field")
  assertEqual(toString(wrapHead(w)), "1.5", "generic function reading an element")
  assertEqual(toString(w.cells[2]), "0.5", "closed read of the field")
  assertEqualInt(wrapAll(w).length, 3, "generic function returning the field")
  assertEqual(showDouble(wrapAll(w)), "1.5;2.25;0.5;", "the field's elements")
  assertEqualInt(countOf(Has(items = mkDouble())), 3, "union payload")
  assertEqualInt(countOf[Double](Nothing), 0, "the other case")
  match Has(items = mkDouble()) {
    case Has(items) -> assertEqual(toString(items[1]), "2.25", "union payload element")
    case Nothing -> assertTrue(false, "union payload missing")
  }
}

test "Double: a closure capturing a slice and a lambda over slice[T]" {
  val xs = mkDouble()
  val capture = { n: Int -> xs.length + n }
  assertEqualInt(capture(1), 4, "captured slice")
  val pick = { i: Int -> toString(xs[i]) }
  assertEqual(pick(2), "0.5", "captured element")
  assertEqualInt(applyTo({ s: slice[Double] -> s.length }, xs), 3, "lambda taking the slice through slice[T]")
}

record BoxDouble {
  data: slice[Double]
}

impl Sink[Double] for BoxDouble {
  func put(self: in BoxDouble, xs: in slice[Double]): Int = xs.length + data.length
  func get(self: in BoxDouble): slice[Double] = data
}

func putViaDouble(s: in Sink[Double], xs: in slice[Double]): Int = s.put(xs)

func getViaDouble(s: in Sink[Double]): slice[Double] = s.get()

test "Double: an impl of a generic interface takes and returns slice[T]" {
  val s = BoxDouble(data = mkDouble())
  assertEqualInt(s.put(mkDouble()), 6, "direct call")
  assertEqualInt(putViaDouble(s, mkDouble()), 6, "through the interface")
  assertEqualInt(getViaDouble(s).length, 3, "result through the interface")
  assertEqual(toString(getViaDouble(s)[2]), "0.5", "element of the result")
  assertEqual(toString(s.data[0]), "1.5", "the record's own field")
}

async func makeAsyncDouble(n: in Int): slice[Double] {
  var xs: slice[Double] = []
  var i = 0
  while i < n {
    xs = xs.append(2.25)
    i = i + 1
  }
  return xs
}

async func lenAsyncDouble(xs: in slice[Double]): Int {
  return xs.length
}

test "Double: an async result and argument, and a spawned task" {
  val xs = await makeAsyncDouble(4)
  assertEqualInt(xs.length, 4, "async result")
  assertEqual(toString(xs[3]), "2.25", "async element")
  assertEqualInt(await lenAsyncDouble(xs), 4, "async argument")
  scope {
    val t = spawn makeAsyncDouble(3)
    val u = spawn lenAsyncDouble(xs)
    val got = await t
    assertEqualInt(got.length, 3, "Task[slice[T]] result")
    assertEqualInt(await u, 4, "spawned argument")
  }
}

test "Double: List, Option and Result holding slices keep the array" {
  val lst: List[slice[Double]] = newList()
  lst.add(mkDouble())
  lst.add(mkDouble().append(2.25))
  assertEqualInt(lst[1].length, 4, "List element")
  assertEqual(showDouble(lst[0]), "1.5;2.25;0.5;", "List element contents")
  val o: Option[slice[Double]] = Some(value = mkDouble())
  match o {
    case Some(v) -> assertEqual(toString(v[2]), "0.5", "Option payload")
    case None -> assertTrue(false, "Option payload missing")
  }
  val r: Result[slice[Double], String] = Ok(value = mkDouble())
  match r {
    case Ok(v) -> assertEqualInt(v.length, 3, "Result payload")
    case Err(_) -> assertTrue(false, "Result payload missing")
  }
}

// ---- Float ----
func mkFloat(): slice[Float] {
  val xs: slice[Float] = [1.5f32, 2.25f32, 0.5f32]
  xs
}

func showFloat(xs: in slice[Float]): String {
  var s = ""
  for x in xs {
    s = s + toString(x) + ";"
  }
  s
}

test "Float: literal, index, length, for loop and the builtins" {
  val xs = mkFloat()
  assertEqualInt(xs.length, 3, "length")
  assertEqual(toString(xs[0]), "1.5", "index 0")
  assertEqual(toString(xs[1]), "2.25", "index 1")
  assertEqual(toString(xs[2]), "0.5", "index 2")
  assertEqual(showFloat(xs), "1.5;2.25;0.5;", "for loop")
  val more = xs.append(1.5f32)
  assertEqualInt(more.length, 4, "append length")
  assertEqual(toString(more[3]), "1.5", "append element")
  assertEqualInt(xs.length, 3, "append does not change its source")
  val both = xs.concat(more)
  assertEqualInt(both.length, 7, "concat length")
  assertEqual(toString(both[6]), "1.5", "concat tail")
  assertEqual(toString(both[1]), "2.25", "concat head")
  val mid = both.slice(1, 4)
  assertEqualInt(mid.length, 3, "slice(a, b) length")
  assertEqual(showFloat(mid), "2.25;0.5;1.5;", "slice(a, b)")
  val xl = xs.toList()
  assertEqualInt(xl.count, 3, "toList count")
  assertEqual(toString(xl[1]), "2.25", "toList element")
  val back = xl.toArray()
  assertEqualInt(back.length, 3, "List.toArray length")
  assertEqual(showFloat(back), "1.5;2.25;0.5;", "List.toArray contents")
  val arr: array[3, Float] = [1.5f32, 2.25f32, 0.5f32]
  val fromArr = arr.toSlice()
  assertEqual(showFloat(fromArr), "1.5;2.25;0.5;", "array.toSlice")
  val ident = xs.toArray()
  assertEqual(showFloat(ident), "1.5;2.25;0.5;", "slice.toArray")
}

test "Float: a slice is equal to itself and an empty one has no elements" {
  val xs = mkFloat()
  assertTrue(xs == xs, "same slice")
  val none: slice[Float] = []
  assertEqualInt(none.length, 0, "empty literal")
  assertEqual(showFloat(none), "", "empty loop")
  assertEqualInt(none.append(2.25f32).length, 1, "append to empty")
}

test "Float: passed to and returned from a generic function" {
  val e = echo(mkFloat())
  assertEqualInt(e.length, 3, "echoed length")
  assertEqual(toString(e[2]), "0.5", "echoed element")
  assertEqual(toString(firstOr(mkFloat(), 2.25f32)), "1.5", "first element through slice[T]")
  assertEqual(toString(lastOf(mkFloat())), "0.5", "last element through slice[T]")
  val none: slice[Float] = []
  assertEqual(toString(firstOr(none, 2.25f32)), "2.25", "default through slice[T]")
  val g = grow(mkFloat(), 2.25f32)
  assertEqualInt(g.length, 4, "grown length")
  assertEqual(toString(g[3]), "2.25", "grown tail")
  assertEqual(showFloat(joinTwo(mkFloat(), mkFloat())), "1.5;2.25;0.5;1.5;2.25;0.5;", "concat through slice[T]")
  assertEqual(showFloat(middle(mkFloat())), "2.25;0.5;", "slice through slice[T]")
  assertEqualInt(countAll(mkFloat()), 3, "for loop through slice[T]")
  assertEqual(toString(listOf(mkFloat())[2]), "0.5", "toList through slice[T]")
  assertEqual(showAll(mkFloat()), "1.5;2.25;0.5;", "show through slice[T]")
}

test "Float: a generic record field and a generic union payload of type slice[T]" {
  val w = Wrap(cells = mkFloat())
  assertEqualInt(wrapCount(w), 3, "generic function over the field")
  assertEqual(toString(wrapHead(w)), "1.5", "generic function reading an element")
  assertEqual(toString(w.cells[2]), "0.5", "closed read of the field")
  assertEqualInt(wrapAll(w).length, 3, "generic function returning the field")
  assertEqual(showFloat(wrapAll(w)), "1.5;2.25;0.5;", "the field's elements")
  assertEqualInt(countOf(Has(items = mkFloat())), 3, "union payload")
  assertEqualInt(countOf[Float](Nothing), 0, "the other case")
  match Has(items = mkFloat()) {
    case Has(items) -> assertEqual(toString(items[1]), "2.25", "union payload element")
    case Nothing -> assertTrue(false, "union payload missing")
  }
}

test "Float: a closure capturing a slice and a lambda over slice[T]" {
  val xs = mkFloat()
  val capture = { n: Int -> xs.length + n }
  assertEqualInt(capture(1), 4, "captured slice")
  val pick = { i: Int -> toString(xs[i]) }
  assertEqual(pick(2), "0.5", "captured element")
  assertEqualInt(applyTo({ s: slice[Float] -> s.length }, xs), 3, "lambda taking the slice through slice[T]")
}

record BoxFloat {
  data: slice[Float]
}

impl Sink[Float] for BoxFloat {
  func put(self: in BoxFloat, xs: in slice[Float]): Int = xs.length + data.length
  func get(self: in BoxFloat): slice[Float] = data
}

func putViaFloat(s: in Sink[Float], xs: in slice[Float]): Int = s.put(xs)

func getViaFloat(s: in Sink[Float]): slice[Float] = s.get()

test "Float: an impl of a generic interface takes and returns slice[T]" {
  val s = BoxFloat(data = mkFloat())
  assertEqualInt(s.put(mkFloat()), 6, "direct call")
  assertEqualInt(putViaFloat(s, mkFloat()), 6, "through the interface")
  assertEqualInt(getViaFloat(s).length, 3, "result through the interface")
  assertEqual(toString(getViaFloat(s)[2]), "0.5", "element of the result")
  assertEqual(toString(s.data[0]), "1.5", "the record's own field")
}

async func makeAsyncFloat(n: in Int): slice[Float] {
  var xs: slice[Float] = []
  var i = 0
  while i < n {
    xs = xs.append(2.25f32)
    i = i + 1
  }
  return xs
}

async func lenAsyncFloat(xs: in slice[Float]): Int {
  return xs.length
}

test "Float: an async result and argument, and a spawned task" {
  val xs = await makeAsyncFloat(4)
  assertEqualInt(xs.length, 4, "async result")
  assertEqual(toString(xs[3]), "2.25", "async element")
  assertEqualInt(await lenAsyncFloat(xs), 4, "async argument")
  scope {
    val t = spawn makeAsyncFloat(3)
    val u = spawn lenAsyncFloat(xs)
    val got = await t
    assertEqualInt(got.length, 3, "Task[slice[T]] result")
    assertEqualInt(await u, 4, "spawned argument")
  }
}

test "Float: List, Option and Result holding slices keep the array" {
  val lst: List[slice[Float]] = newList()
  lst.add(mkFloat())
  lst.add(mkFloat().append(2.25f32))
  assertEqualInt(lst[1].length, 4, "List element")
  assertEqual(showFloat(lst[0]), "1.5;2.25;0.5;", "List element contents")
  val o: Option[slice[Float]] = Some(value = mkFloat())
  match o {
    case Some(v) -> assertEqual(toString(v[2]), "0.5", "Option payload")
    case None -> assertTrue(false, "Option payload missing")
  }
  val r: Result[slice[Float], String] = Ok(value = mkFloat())
  match r {
    case Ok(v) -> assertEqualInt(v.length, 3, "Result payload")
    case Err(_) -> assertTrue(false, "Result payload missing")
  }
}

// ---- Bool ----
func mkBool(): slice[Bool] {
  val xs: slice[Bool] = [true, false, true]
  xs
}

func showBool(xs: in slice[Bool]): String {
  var s = ""
  for x in xs {
    s = s + toString(x) + ";"
  }
  s
}

test "Bool: literal, index, length, for loop and the builtins" {
  val xs = mkBool()
  assertEqualInt(xs.length, 3, "length")
  assertEqual(toString(xs[0]), "true", "index 0")
  assertEqual(toString(xs[1]), "false", "index 1")
  assertEqual(toString(xs[2]), "true", "index 2")
  assertEqual(showBool(xs), "true;false;true;", "for loop")
  val more = xs.append(true)
  assertEqualInt(more.length, 4, "append length")
  assertEqual(toString(more[3]), "true", "append element")
  assertEqualInt(xs.length, 3, "append does not change its source")
  val both = xs.concat(more)
  assertEqualInt(both.length, 7, "concat length")
  assertEqual(toString(both[6]), "true", "concat tail")
  assertEqual(toString(both[1]), "false", "concat head")
  val mid = both.slice(1, 4)
  assertEqualInt(mid.length, 3, "slice(a, b) length")
  assertEqual(showBool(mid), "false;true;true;", "slice(a, b)")
  val xl = xs.toList()
  assertEqualInt(xl.count, 3, "toList count")
  assertEqual(toString(xl[1]), "false", "toList element")
  val back = xl.toArray()
  assertEqualInt(back.length, 3, "List.toArray length")
  assertEqual(showBool(back), "true;false;true;", "List.toArray contents")
  val arr: array[3, Bool] = [true, false, true]
  val fromArr = arr.toSlice()
  assertEqual(showBool(fromArr), "true;false;true;", "array.toSlice")
  val ident = xs.toArray()
  assertEqual(showBool(ident), "true;false;true;", "slice.toArray")
}

test "Bool: a slice is equal to itself and an empty one has no elements" {
  val xs = mkBool()
  assertTrue(xs == xs, "same slice")
  val none: slice[Bool] = []
  assertEqualInt(none.length, 0, "empty literal")
  assertEqual(showBool(none), "", "empty loop")
  assertEqualInt(none.append(false).length, 1, "append to empty")
}

test "Bool: passed to and returned from a generic function" {
  val e = echo(mkBool())
  assertEqualInt(e.length, 3, "echoed length")
  assertEqual(toString(e[2]), "true", "echoed element")
  assertEqual(toString(firstOr(mkBool(), false)), "true", "first element through slice[T]")
  assertEqual(toString(lastOf(mkBool())), "true", "last element through slice[T]")
  val none: slice[Bool] = []
  assertEqual(toString(firstOr(none, false)), "false", "default through slice[T]")
  val g = grow(mkBool(), false)
  assertEqualInt(g.length, 4, "grown length")
  assertEqual(toString(g[3]), "false", "grown tail")
  assertEqual(showBool(joinTwo(mkBool(), mkBool())), "true;false;true;true;false;true;", "concat through slice[T]")
  assertEqual(showBool(middle(mkBool())), "false;true;", "slice through slice[T]")
  assertEqualInt(countAll(mkBool()), 3, "for loop through slice[T]")
  assertEqual(toString(listOf(mkBool())[2]), "true", "toList through slice[T]")
  assertEqual(showAll(mkBool()), "true;false;true;", "show through slice[T]")
}

test "Bool: a generic record field and a generic union payload of type slice[T]" {
  val w = Wrap(cells = mkBool())
  assertEqualInt(wrapCount(w), 3, "generic function over the field")
  assertEqual(toString(wrapHead(w)), "true", "generic function reading an element")
  assertEqual(toString(w.cells[2]), "true", "closed read of the field")
  assertEqualInt(wrapAll(w).length, 3, "generic function returning the field")
  assertEqual(showBool(wrapAll(w)), "true;false;true;", "the field's elements")
  assertEqualInt(countOf(Has(items = mkBool())), 3, "union payload")
  assertEqualInt(countOf[Bool](Nothing), 0, "the other case")
  match Has(items = mkBool()) {
    case Has(items) -> assertEqual(toString(items[1]), "false", "union payload element")
    case Nothing -> assertTrue(false, "union payload missing")
  }
}

test "Bool: a closure capturing a slice and a lambda over slice[T]" {
  val xs = mkBool()
  val capture = { n: Int -> xs.length + n }
  assertEqualInt(capture(1), 4, "captured slice")
  val pick = { i: Int -> toString(xs[i]) }
  assertEqual(pick(2), "true", "captured element")
  assertEqualInt(applyTo({ s: slice[Bool] -> s.length }, xs), 3, "lambda taking the slice through slice[T]")
}

record BoxBool {
  data: slice[Bool]
}

impl Sink[Bool] for BoxBool {
  func put(self: in BoxBool, xs: in slice[Bool]): Int = xs.length + data.length
  func get(self: in BoxBool): slice[Bool] = data
}

func putViaBool(s: in Sink[Bool], xs: in slice[Bool]): Int = s.put(xs)

func getViaBool(s: in Sink[Bool]): slice[Bool] = s.get()

test "Bool: an impl of a generic interface takes and returns slice[T]" {
  val s = BoxBool(data = mkBool())
  assertEqualInt(s.put(mkBool()), 6, "direct call")
  assertEqualInt(putViaBool(s, mkBool()), 6, "through the interface")
  assertEqualInt(getViaBool(s).length, 3, "result through the interface")
  assertEqual(toString(getViaBool(s)[2]), "true", "element of the result")
  assertEqual(toString(s.data[0]), "true", "the record's own field")
}

async func makeAsyncBool(n: in Int): slice[Bool] {
  var xs: slice[Bool] = []
  var i = 0
  while i < n {
    xs = xs.append(false)
    i = i + 1
  }
  return xs
}

async func lenAsyncBool(xs: in slice[Bool]): Int {
  return xs.length
}

test "Bool: an async result and argument, and a spawned task" {
  val xs = await makeAsyncBool(4)
  assertEqualInt(xs.length, 4, "async result")
  assertEqual(toString(xs[3]), "false", "async element")
  assertEqualInt(await lenAsyncBool(xs), 4, "async argument")
  scope {
    val t = spawn makeAsyncBool(3)
    val u = spawn lenAsyncBool(xs)
    val got = await t
    assertEqualInt(got.length, 3, "Task[slice[T]] result")
    assertEqualInt(await u, 4, "spawned argument")
  }
}

test "Bool: List, Option and Result holding slices keep the array" {
  val lst: List[slice[Bool]] = newList()
  lst.add(mkBool())
  lst.add(mkBool().append(false))
  assertEqualInt(lst[1].length, 4, "List element")
  assertEqual(showBool(lst[0]), "true;false;true;", "List element contents")
  val o: Option[slice[Bool]] = Some(value = mkBool())
  match o {
    case Some(v) -> assertEqual(toString(v[2]), "true", "Option payload")
    case None -> assertTrue(false, "Option payload missing")
  }
  val r: Result[slice[Bool], String] = Ok(value = mkBool())
  match r {
    case Ok(v) -> assertEqualInt(v.length, 3, "Result payload")
    case Err(_) -> assertTrue(false, "Result payload missing")
  }
}

// ---- Char ----
func mkChar(): slice[Char] {
  val xs: slice[Char] = ['a', 'b', 'z']
  xs
}

func showChar(xs: in slice[Char]): String {
  var s = ""
  for x in xs {
    s = s + toString(x) + ";"
  }
  s
}

test "Char: literal, index, length, for loop and the builtins" {
  val xs = mkChar()
  assertEqualInt(xs.length, 3, "length")
  assertEqual(toString(xs[0]), "a", "index 0")
  assertEqual(toString(xs[1]), "b", "index 1")
  assertEqual(toString(xs[2]), "z", "index 2")
  assertEqual(showChar(xs), "a;b;z;", "for loop")
  val more = xs.append('a')
  assertEqualInt(more.length, 4, "append length")
  assertEqual(toString(more[3]), "a", "append element")
  assertEqualInt(xs.length, 3, "append does not change its source")
  val both = xs.concat(more)
  assertEqualInt(both.length, 7, "concat length")
  assertEqual(toString(both[6]), "a", "concat tail")
  assertEqual(toString(both[1]), "b", "concat head")
  val mid = both.slice(1, 4)
  assertEqualInt(mid.length, 3, "slice(a, b) length")
  assertEqual(showChar(mid), "b;z;a;", "slice(a, b)")
  val xl = xs.toList()
  assertEqualInt(xl.count, 3, "toList count")
  assertEqual(toString(xl[1]), "b", "toList element")
  val back = xl.toArray()
  assertEqualInt(back.length, 3, "List.toArray length")
  assertEqual(showChar(back), "a;b;z;", "List.toArray contents")
  val arr: array[3, Char] = ['a', 'b', 'z']
  val fromArr = arr.toSlice()
  assertEqual(showChar(fromArr), "a;b;z;", "array.toSlice")
  val ident = xs.toArray()
  assertEqual(showChar(ident), "a;b;z;", "slice.toArray")
}

test "Char: a slice is equal to itself and an empty one has no elements" {
  val xs = mkChar()
  assertTrue(xs == xs, "same slice")
  val none: slice[Char] = []
  assertEqualInt(none.length, 0, "empty literal")
  assertEqual(showChar(none), "", "empty loop")
  assertEqualInt(none.append('b').length, 1, "append to empty")
}

test "Char: passed to and returned from a generic function" {
  val e = echo(mkChar())
  assertEqualInt(e.length, 3, "echoed length")
  assertEqual(toString(e[2]), "z", "echoed element")
  assertEqual(toString(firstOr(mkChar(), 'b')), "a", "first element through slice[T]")
  assertEqual(toString(lastOf(mkChar())), "z", "last element through slice[T]")
  val none: slice[Char] = []
  assertEqual(toString(firstOr(none, 'b')), "b", "default through slice[T]")
  val g = grow(mkChar(), 'b')
  assertEqualInt(g.length, 4, "grown length")
  assertEqual(toString(g[3]), "b", "grown tail")
  assertEqual(showChar(joinTwo(mkChar(), mkChar())), "a;b;z;a;b;z;", "concat through slice[T]")
  assertEqual(showChar(middle(mkChar())), "b;z;", "slice through slice[T]")
  assertEqualInt(countAll(mkChar()), 3, "for loop through slice[T]")
  assertEqual(toString(listOf(mkChar())[2]), "z", "toList through slice[T]")
  assertEqual(showAll(mkChar()), "a;b;z;", "show through slice[T]")
}

test "Char: a generic record field and a generic union payload of type slice[T]" {
  val w = Wrap(cells = mkChar())
  assertEqualInt(wrapCount(w), 3, "generic function over the field")
  assertEqual(toString(wrapHead(w)), "a", "generic function reading an element")
  assertEqual(toString(w.cells[2]), "z", "closed read of the field")
  assertEqualInt(wrapAll(w).length, 3, "generic function returning the field")
  assertEqual(showChar(wrapAll(w)), "a;b;z;", "the field's elements")
  assertEqualInt(countOf(Has(items = mkChar())), 3, "union payload")
  assertEqualInt(countOf[Char](Nothing), 0, "the other case")
  match Has(items = mkChar()) {
    case Has(items) -> assertEqual(toString(items[1]), "b", "union payload element")
    case Nothing -> assertTrue(false, "union payload missing")
  }
}

test "Char: a closure capturing a slice and a lambda over slice[T]" {
  val xs = mkChar()
  val capture = { n: Int -> xs.length + n }
  assertEqualInt(capture(1), 4, "captured slice")
  val pick = { i: Int -> toString(xs[i]) }
  assertEqual(pick(2), "z", "captured element")
  assertEqualInt(applyTo({ s: slice[Char] -> s.length }, xs), 3, "lambda taking the slice through slice[T]")
}

record BoxChar {
  data: slice[Char]
}

impl Sink[Char] for BoxChar {
  func put(self: in BoxChar, xs: in slice[Char]): Int = xs.length + data.length
  func get(self: in BoxChar): slice[Char] = data
}

func putViaChar(s: in Sink[Char], xs: in slice[Char]): Int = s.put(xs)

func getViaChar(s: in Sink[Char]): slice[Char] = s.get()

test "Char: an impl of a generic interface takes and returns slice[T]" {
  val s = BoxChar(data = mkChar())
  assertEqualInt(s.put(mkChar()), 6, "direct call")
  assertEqualInt(putViaChar(s, mkChar()), 6, "through the interface")
  assertEqualInt(getViaChar(s).length, 3, "result through the interface")
  assertEqual(toString(getViaChar(s)[2]), "z", "element of the result")
  assertEqual(toString(s.data[0]), "a", "the record's own field")
}

async func makeAsyncChar(n: in Int): slice[Char] {
  var xs: slice[Char] = []
  var i = 0
  while i < n {
    xs = xs.append('b')
    i = i + 1
  }
  return xs
}

async func lenAsyncChar(xs: in slice[Char]): Int {
  return xs.length
}

test "Char: an async result and argument, and a spawned task" {
  val xs = await makeAsyncChar(4)
  assertEqualInt(xs.length, 4, "async result")
  assertEqual(toString(xs[3]), "b", "async element")
  assertEqualInt(await lenAsyncChar(xs), 4, "async argument")
  scope {
    val t = spawn makeAsyncChar(3)
    val u = spawn lenAsyncChar(xs)
    val got = await t
    assertEqualInt(got.length, 3, "Task[slice[T]] result")
    assertEqualInt(await u, 4, "spawned argument")
  }
}

test "Char: List, Option and Result holding slices keep the array" {
  val lst: List[slice[Char]] = newList()
  lst.add(mkChar())
  lst.add(mkChar().append('b'))
  assertEqualInt(lst[1].length, 4, "List element")
  assertEqual(showChar(lst[0]), "a;b;z;", "List element contents")
  val o: Option[slice[Char]] = Some(value = mkChar())
  match o {
    case Some(v) -> assertEqual(toString(v[2]), "z", "Option payload")
    case None -> assertTrue(false, "Option payload missing")
  }
  val r: Result[slice[Char], String] = Ok(value = mkChar())
  match r {
    case Ok(v) -> assertEqualInt(v.length, 3, "Result payload")
    case Err(_) -> assertTrue(false, "Result payload missing")
  }
}
