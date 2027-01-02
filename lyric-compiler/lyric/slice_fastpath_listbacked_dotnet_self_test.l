//! slice_fastpath_listbacked_dotnet_self_test.l — the slices MSIL holds as a
//! `List`, and the host values that must not become one.
//!
//! A slice of records is a `List<object>` behind a `T[]` signature (D1133), so
//! its index reads, `length`, `for`, `slice`, `concat` and `append` go through
//! `IList`.  A slice of scalars or strings is always a genuine `T[]`: a host
//! member that returns another enumerable is copied into one where the value
//! crosses in (#9272).
//!
//! dotnet-only: the extern bindings are test-only and the representation exists
//! only on MSIL.
//!
//!   lyric test --target dotnet lyric-compiler/lyric/slice_fastpath_listbacked_dotnet_self_test.l
@test_module
package Lyric.SliceFastpathListBackedDotnetSelfTest

import Std.Core
import Std.Testing

extern type NetType = "System.Type"

record Item {
  name: String
}

@externInstance
@externTarget("System.Object.GetType")
func itemsRuntimeType(o: in slice[Item]): NetType = ()

@externInstance
@externTarget("System.Object.GetType")
func stringsRuntimeType(o: in slice[String]): NetType = ()

@externInstance
@externTarget("System.Object.ToString")
func typeName(t: in NetType): String = ()

@externTarget("System.Linq.Enumerable.ToList")
func toList(xs: in slice[String]): slice[String] = ()

@externStatic
@externTarget("System.IO.Path.Combine")
func pathCombine(parts: in slice[String]): String = ""

func items(): slice[Item] {
  [Item(name = "a"), Item(name = "b"), Item(name = "c")]
}

test "a slice of records is List-backed" {
  val name = typeName(itemsRuntimeType(items()))
  assertTrue(name.startsWith("System.Collections.Generic.List"), "runtime type: " + name)
}

test "record slice index read and length" {
  val xs = items()
  assertEqual(xs[0].name, "a", "first")
  assertEqual(xs[2].name, "c", "last")
  assertEqualInt(xs.length, 3, "length")
}

test "record slice for iteration" {
  var acc = ""
  for x in items() {
    acc = acc + x.name
  }
  assertEqual(acc, "abc", "every element in order")
}

test "record slice copies" {
  val xs = items()
  val sub = xs.slice(1, 3)
  assertEqualInt(sub.length, 2, "sub-slice length")
  assertEqual(sub[0].name + sub[1].name, "bc", "sub-slice elements")
  val both = xs.concat(sub)
  assertEqualInt(both.length, 5, "concat length")
  assertEqual(both[4].name, "c", "concat tail")
  val more = xs.append(Item(name = "d"))
  assertEqual(more[3].name, "d", "append tail")
  assertEqual(more[0].name, "a", "append head")
}

test "a record slice returned by a closure" {
  val g = { -> items() }
  assertEqual(g()[1].name, "b", "closure result")
}

test "a host List bound to a String slice is a real array (#9272)" {
  val xs = toList(["a", "b", "c"])
  assertEqual(typeName(stringsRuntimeType(xs)), "System.String[]", "converted where it crossed in")
  assertEqual(xs[1], "b", "index")
  assertEqual(xs.slice(1, 3).concat(xs).append("d")[5], "d", "copies")
  val g = { -> toList(["x", "y"]) }
  assertEqual(pathCombine(g()), "x/y", "closure result")
}

extern type HostEnv = "System.Environment"

// A slice of `T?` is an `object[]`, and is read as one (#9272).
func countAndJoin(o: in String?): String {
  val xs: slice[String?] = [o, o]
  var joined = toString(xs.length)
  for x in xs {
    joined = joined + "," + (x ?? "none")
  }
  joined + "," + toString(xs.slice(0, 1).length) + "," + toString(xs.concat(xs).length)
}

test "a slice of T? reads and copies as the object array it is (#9272)" {
  // No Lyric value converts to `String?` (#10613): the present one comes from the host.
  HostEnv.SetEnvironmentVariable("LYRIC_SLICE_SELFTEST_9272", "a")
  assertEqual(
    countAndJoin(HostEnv.GetEnvironmentVariable("LYRIC_SLICE_SELFTEST_9272")),
    "2,a,a,1,4",
    "a present element"
  )
  val none: String? = default()
  assertEqual(countAndJoin(none), "2,none,none,1,4", "a missing element")
}

@externTarget("System.Linq.Enumerable.ToList")
func listedNullable(xs: in slice[String]): slice[String?] = ()

test "a host List bound to a slice of T? is a real array (#9272)" {
  val v = listedNullable(["a", "b"])
  assertEqual(toString(v.length) + "," + (v[1] ?? "none"), "2,b", "read as an array")
}
