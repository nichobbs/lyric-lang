//! slice_byte_jvm_self_test.l - the erasure boundaries of `slice[Byte]` on the JVM (D1514, #9245).
//!
//! On the JVM a `slice[Byte]` is a primitive `byte[]` and every other slice an `Object[]` of boxed elements, while generic code is erased:
//! a `slice[T]` slot is an `Object` that is either at run time.  A missed boundary is a `ClassCastException` or a wrong value, so each
//! way a `slice[Byte]` meets generic code has a case here: a generic function's parameter and result, a generic record field, a
//! closure capture and a lambda over `slice[T]`, a generic interface implemented at `Byte`, async results and `Task`, `List`, `Option`
//! and `Result` holding slices, and the slice builtins.  The same file runs on dotnet, where a slice is one representation, so a
//! difference is a parity bug:
//!
//!   lyric test --target dotnet lyric-compiler/jvm/slice_byte_jvm_self_test.l
//!   lyric test --target jvm    lyric-compiler/jvm/slice_byte_jvm_self_test.l
@test_module
package Jvm.SliceByteJvmSelfTest

import Std.Core
import Std.Testing
import Std.Collections
import Std.Encoding

func bytesOf(): slice[Byte] {
  val xs: slice[Byte] = [1.toByte(), 2.toByte(), 200.toByte()]
  xs
}

func sumBytes(xs: in slice[Byte]): Int {
  var n = 0
  for b in xs {
    n = n + b.toInt()
  }
  n
}

test "literal, index, length, for loop and the builtins of a slice[Byte]" {
  val xs = bytesOf()
  assertEqualInt(xs.length, 3, "length")
  assertEqualInt(xs[0].toInt(), 1, "index 0")
  assertEqualInt(xs[2].toInt(), 200, "a Byte above 127 stays unsigned")
  assertEqualInt(sumBytes(xs), 203, "for loop")
  val more = xs.append(7.toByte())
  assertEqualInt(more.length, 4, "append length")
  assertEqualInt(more[3].toInt(), 7, "append element")
  assertEqualInt(xs.length, 3, "append does not change its source")
  val both = xs.concat(more)
  assertEqualInt(both.length, 7, "concat length")
  assertEqualInt(both[6].toInt(), 7, "concat tail")
  val mid = both.slice(1, 4)
  assertEqualInt(mid.length, 3, "slice(a, b) length")
  assertEqualInt(mid[0].toInt(), 2, "slice(a, b) head")
  val xl = xs.toList()
  assertEqualInt(xl.count, 3, "toList count")
  assertEqualInt(xl[2].toInt(), 200, "toList element")
  val back = xl.toArray()
  assertEqualInt(back.length, 3, "List[Byte].toArray length")
  assertEqualInt(sumBytes(back), 203, "List[Byte].toArray contents")
}

test "a slice[Byte] is equal to itself and an empty one has no elements" {
  val xs = bytesOf()
  assertTrue(xs == xs, "same slice")
  val none: slice[Byte] = []
  assertEqualInt(none.length, 0, "empty literal")
  assertEqualInt(sumBytes(none), 0, "empty loop")
}

// A generic function over slice[T]: the parameter and the result cross the erased boundary at Byte and at other element types.
func echo[T](xs: in slice[T]): slice[T] = xs

func firstOr[T](xs: in slice[T], d: in T): T {
  if xs.length == 0 {
    d
  } else {
    xs[0]
  }
}

func grow[T](xs: in slice[T], x: in T): slice[T] = xs.append(x)

test "a slice[Byte] passed to and returned from a generic function" {
  val e = echo(bytesOf())
  assertEqualInt(e.length, 3, "echoed length")
  assertEqualInt(e[2].toInt(), 200, "echoed element")
  assertEqualInt(firstOr(bytesOf(), 9.toByte()).toInt(), 1, "first element through slice[T]")
  val g = grow(bytesOf(), 5.toByte())
  assertEqualInt(g.length, 4, "grown length")
  assertEqualInt(g[3].toInt(), 5, "grown tail")
  val ints: slice[Int] = [4, 5, 6]
  assertEqualInt(echo(ints)[1], 5, "slice[Int] through the same function")
  val names: slice[String] = ["a", "bc"]
  assertEqualInt(grow(names, "def")[2].length, 3, "slice[String] through the same function")
}

// A generic record whose field is a slice[T] (read by generic functions: a generic record's own members over a slice[T] are not lowered
// from the typed IR on dotnet yet).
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

test "a generic record field and a generic union payload of type slice[T] at Byte" {
  val w = Wrap(cells = bytesOf())
  assertEqualInt(wrapCount(w), 3, "generic function over the field")
  assertEqualInt(wrapHead(w).toInt(), 1, "generic function reading an element")
  assertEqualInt(w.cells[2].toInt(), 200, "closed read of the field")
  assertEqualInt(wrapAll(w).length, 3, "generic function returning the field")
  val ws = Wrap(cells = ["x", "yz"])
  assertEqualInt(wrapHead(ws).length, 1, "the same record at String")
  assertEqualInt(countOf(Has(items = bytesOf())), 3, "union payload at Byte")
  val ints: slice[Int] = [1, 2]
  assertEqualInt(countOf(Has(items = ints)), 2, "union payload at Int")
  assertEqualInt(countOf[Int](Nothing), 0, "the other case")
}

func applyTo[T](f: (slice[T]) -> Int, xs: in slice[T]): Int = f(xs)

test "a closure capturing a slice[Byte] and a lambda over slice[T] called at Byte" {
  val xs = bytesOf()
  val capture = { n: Int -> sumBytes(xs) + n }
  assertEqualInt(capture(1), 204, "captured slice")
  assertEqualInt(applyTo({ s: slice[Byte] -> s.length }, xs), 3, "lambda taking slice[Byte] through slice[T]")
  val strs: slice[String] = ["a"]
  assertEqualInt(applyTo({ s: slice[String] -> s.length }, strs), 1, "the same function at String")
}

// A generic interface implemented at Byte: the method takes and returns slice[T].
interface Sink[T] {
  func put(self: in Self, xs: in slice[T]): Int
  func get(self: in Self): slice[T]
}

record ByteSink {
  data: slice[Byte]
}

impl Sink[Byte] for ByteSink {
  func put(self: in ByteSink, xs: in slice[Byte]): Int = xs.length + data.length
  func get(self: in ByteSink): slice[Byte] = data
}

func putVia(s: in Sink[Byte], xs: in slice[Byte]): Int = s.put(xs)

func getVia(s: in Sink[Byte]): slice[Byte] = s.get()

test "an impl of a generic interface at Byte takes and returns slice[T]" {
  val s = ByteSink(data = bytesOf())
  assertEqualInt(s.put(bytesOf()), 6, "direct call")
  assertEqualInt(putVia(s, bytesOf()), 6, "through the interface")
  assertEqualInt(getVia(s).length, 3, "result through the interface")
  assertEqualInt(getVia(s)[2].toInt(), 200, "element of the result")
}

async func makeBytes(n: in Int): slice[Byte] {
  var xs: slice[Byte] = []
  var i = 0
  while i < n {
    xs = xs.append((i + 1).toByte())
    i = i + 1
  }
  return xs
}

async func sumAsync(xs: in slice[Byte]): Int {
  return sumBytes(xs)
}

test "slice[Byte] as an async result and an async argument, and in a spawned task" {
  val xs = await makeBytes(4)
  assertEqualInt(xs.length, 4, "async result")
  assertEqualInt(await sumAsync(xs), 10, "async argument")
  scope {
    val t = spawn makeBytes(3)
    val u = spawn sumAsync(xs)
    val got = await t
    assertEqualInt(got.length, 3, "Task[slice[Byte]] result")
    assertEqualInt(await u, 10, "spawned argument")
  }
}

test "List, Option and Result holding slice[Byte] keep the array" {
  val lst: List[slice[Byte]] = newList()
  lst.add(bytesOf())
  lst.add(bytesOf().append(1.toByte()))
  assertEqualInt(lst[1].length, 4, "List element")
  assertEqualInt(sumBytes(lst[0]), 203, "List element contents")
  val o: Option[slice[Byte]] = Some(value = bytesOf())
  match o {
    case Some(v) -> assertEqualInt(v[2].toInt(), 200, "Option payload")
    case None -> assertTrue(false, "Option payload missing")
  }
  val r: Result[slice[Byte], String] = Ok(value = bytesOf())
  match r {
    case Ok(v) -> assertEqualInt(v.length, 3, "Result payload")
    case Err(_) -> assertTrue(false, "Result payload missing")
  }
}

test "a string's UTF-8 bytes are a slice[Byte] that indexes and iterates" {
  val bs = encodeUtf8("hé")
  assertEqualInt(bs.length, 3, "UTF-8 length of an accented letter")
  assertEqualInt(bs[0].toInt(), 104, "ASCII byte")
  assertEqualInt(bs[1].toInt(), 195, "lead byte above 127 is unsigned")
  assertEqualInt(sumBytes(bs), 104 + 195 + 169, "all bytes")
}
