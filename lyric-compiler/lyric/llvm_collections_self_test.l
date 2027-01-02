//! llvm_collections_self_test.l — end-to-end self-test for N5.8 of
//! `Lyric.LlvmCodegen`: `List[T]` / `Map[K, V]` lowered to the lyric-rt
//! C kernels, `for` loops over lists, indexing, and the reserved
//! `Std.Collections` accessors (`newList` / `newMap` / `mapGet` /
//! `dictGetKeys` / `dictGetValues`).
//!
//! Every case compiles a real program (the native bridge pipeline → clang → run)
//! and asserts its exit code; the ARC-sensitive cases build with
//! `-fsanitize=address`, so a container that under- or over-releases a
//! ref-typed element (String elements, record elements, map values,
//! snapshot lists) fails the run.
//!
//! Requires `clang` on PATH and a built runtime (`make -C lyric-rt`).
//! Run via native `lyric test` with LYRIC_LOAD_COMPILER=1:
//!   make -C lyric-rt && LYRIC_LOAD_COMPILER=1 lyric test lyric-compiler/lyric/llvm_collections_self_test.l
@test_module
package Lyric.LlvmCollectionsSelfTest

import Std.Core
import Std.Collections
import Std.Testing
import Std.File as File
import Std.Path as Path
import Std.Process as Process
import Std.Environment as Environment
import Std.String as Str
import Std.Uuid as Uuid
import Lyric.Emitter
import Lyric.LlvmBridge

// ─────────────────────────────────────────────────────────────────────────────
// Harness (mirrors llvm_heap_self_test.l).
// ─────────────────────────────────────────────────────────────────────────────
record RunOutcome {
  exitCode: Int
  stdout: String
}

func compileAndRunWith(source: in String, sanitize: in Bool): RunOutcome {
  val stdlib = findStdlibSourcesNative()
  if stdlib.count == 0 {
    panic("native stdlib sources not found (run from the repo root or set LYRIC_STD_PATH)")
  }
  val dir = nativeScratchDir("lyric-llvm-coll-selftest")
  val stem = Path.join(dir, "t_" + Uuid.uuidToString(Uuid.newUuid()))
  val flags: List[String] = newList()
  if sanitize {
    flags.add("-fsanitize=address")
  }
  if not compileToNativeWithFlags(source, stem, stdlib, "", "0", flags, newList(), "", true) {
    panic("native compilation failed for a collections self-test program")
  }
  val noArgs: List[String] = newList()
  match Process.runCapture(stem, noArgs, 60000) {
    case Ok(res) -> RunOutcome(exitCode = nativeExitStatus(res.exitCode), stdout = res.stdout)
    case Err(e) -> panic("binary could not be started: " + e)
  }
}

func compileAndRunAsan(source: in String): RunOutcome {
  compileAndRunWith(source, true)
}

// The single-file harness bypasses the stdlib bundle, so programs that
// use mapGet declare Option themselves (a real build gets Std.Core's
// through the import closure).
func optionDecl(): String {
  "union Option[T] {\n  case Some(value: T)\n  case None\n}\n"
}

// ─────────────────────────────────────────────────────────────────────────────
// Tests.
// ─────────────────────────────────────────────────────────────────────────────
test "list of Int: add, for, count" {
  val src = "package T\n" + "import Std.Collections\n" + "func main(): Int {\n" + "  val xs: List[Int] = newList()\n" +
    "  xs.add(7)\n" +
    "  xs.add(35)\n" +
    "  var sum = 0\n" +
    "  for x in xs {\n" +
    "    sum = sum + x\n" +
    "  }\n" +
    "  sum + xs.count\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 44, "list-int: 7+35+2")
}

test "list indexing and set" {
  val src = "package T\n" + "import Std.Collections\n" + "func main(): Int {\n" + "  val xs: List[Int] = newList()\n" +
    "  xs.add(1)\n" +
    "  xs.add(2)\n" +
    "  xs.add(3)\n" +
    "  xs.set(1, 40)\n" +
    "  xs[0] + xs[1] + xs[2]\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 44, "list-index: 1+40+3")
}

test "list insert: add(index, item) prepends, inserts and appends (#7800)" {
  val src = "package T\n" + "import Std.Collections\n" + "func main(): Int {\n" + "  val xs: List[Int] = newList()\n" +
    "  xs.add(20)\n" +
    "  xs.add(0, 10)\n" +
    "  xs.add(2, 40)\n" +
    "  xs.add(2, 30)\n" +
    "  if xs.count == 4 and xs[0] == 10 and xs[1] == 20 and xs[2] == 30 and xs[3] == 40 {\n" +
    "    42\n" +
    "  } else {\n" +
    "    1\n" +
    "  }\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 42, "list-insert: 10 20 30 40")
}

test "list insert of String elements is ARC-checked (#7800)" {
  val src = "package T\n" + "import Std.Collections\n" + "func main(): Int {\n" + "  val xs: List[String] = newList()\n" +
    "  xs.add(\"b\")\n" +
    "  xs.add(0, \"a\")\n" +
    "  xs.add(1, \"xx\")\n" +
    "  var total = 0\n" +
    "  for s in xs {\n" +
    "    total = total + s.length\n" +
    "  }\n" +
    "  total\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 4, "list-insert-string: 1+2+1")
}

test "list insert past the end panics (#7800)" {
  val src = "package T\n" + "import Std.Collections\n" + "func main(): Int {\n" + "  val xs: List[Int] = newList()\n" +
    "  xs.add(1)\n" +
    "  xs.add(5, 9)\n" +
    "  0\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertTrue(r.exitCode != 0, "an index past the end terminates the program")
}

// ── list literals `[...]` (EList lowering, #5977) ─────────────────────────────
test "list literal of Int (expected type from annotation)" {
  val src = "package T\n" + "import Std.Collections\n" + "func main(): Int {\n" + "  val xs: List[Int] = [7, 35]\n" +
    "  var sum = 0\n" +
    "  for x in xs {\n" +
    "    sum = sum + x\n" +
    "  }\n" +
    "  sum + xs.count\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 44, "list-literal-int: 7+35+2")
}

test "list literal of String elements (ARC-checked)" {
  val src = "package T\n" + "import Std.Collections\n" + "func main(): Int {\n" +
    "  val xs: List[String] = [\"a\", \"bb\", \"ccc\"]\n" +
    "  var total = 0\n" +
    "  for s in xs {\n" +
    "    total = total + s.length\n" +
    "  }\n" +
    "  total\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 6, "list-literal-string: 1+2+3")
}

test "empty list literal with an annotation" {
  val src = "package T\n" + "import Std.Collections\n" + "func main(): Int {\n" + "  val xs: List[Int] = []\n" +
    "  xs.add(9)\n" +
    "  xs.count + xs[0]\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 10, "empty-list-literal: count 1 + elem 9")
}

test "bare list literal (element type inferred from the first element)" {
  val src = "package T\n" + "import Std.Collections\n" + "func main(): Int {\n" + "  var sum = 0\n" +
    "  for x in [10, 20, 12] {\n" +
    "    sum = sum + x\n" +
    "  }\n" +
    "  sum\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 42, "bare-list-literal: 10+20+12")
}

test "explicit type arguments construct without an annotation" {
  val src = "package T\n" + "import Std.Collections\n" + "func main(): Int {\n" + "  val xs = newList[Long]()\n" +
    "  xs.add(20)\n" +
    "  xs.add(22)\n" +
    "  var sum = 0\n" +
    "  for x in xs {\n" +
    "    sum = sum + x.toInt()\n" +
    "  }\n" +
    "  sum\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 42, "typeapp-ctor: 20+22")
}

test "newListWithCapacity: explicit type arguments, capacity evaluates for effect" {
  val src = "package T\n" + "import Std.Collections\n" + "ref record Counter {\n" + "  var n: Int\n" + "}\n" +
    "func bump(c: in Counter): Int {\n" +
    "  c.n = c.n + 1\n" +
    "  4\n" +
    "}\n" +
    "func main(): Int {\n" +
    "  val c = Counter(n = 0)\n" +
    "  val xs = newListWithCapacity[Long](bump(c))\n" +
    "  xs.add(20)\n" +
    "  xs.add(21)\n" +
    "  var sum = 0\n" +
    "  for x in xs {\n" +
    "    sum = sum + x.toInt()\n" +
    "  }\n" +
    "  sum + c.n\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 42, "withcapacity-typeapp: 20+21+1")
}

test "list of String releases its elements (ASan)" {
  val src = "package T\n" + "import Std.Collections\n" + "func main(): Int {\n" + "  val xs: List[String] = newList()\n" +
    "  var i = 0\n" +
    "  while i < 100 {\n" +
    "    xs.add(\"item-\" + i.toString())\n" +
    "    i = i + 1\n" +
    "  }\n" +
    "  xs.set(5, \"replaced\")\n" +
    "  xs.removeAt(0)\n" +
    "  val probe = xs[4]\n" +
    "  val n = probe.length\n" +
    "  xs.clear()\n" +
    "  n + xs.count\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 8, "list-string: \"replaced\".length")
}

test "list of records: churn, break, continue (ASan)" {
  val src = "package T\n" + "import Std.Collections\n" + "record Box {\n" + "  label: String\n" + "  n: Int\n" + "}\n" +
    "func main(): Int {\n" +
    "  val xs: List[Box] = newList()\n" +
    "  var i = 0\n" +
    "  while i < 50 {\n" +
    "    xs.add(Box(label = \"item-\" + i.toString(), n = i))\n" +
    "    i = i + 1\n" +
    "  }\n" +
    "  xs.set(10, Box(label = \"replaced\", n = 1000))\n" +
    "  xs.removeAt(0)\n" +
    "  var total = 0\n" +
    "  for b in xs {\n" +
    "    if b.n == 1000 {\n" +
    "      continue\n" +
    "    }\n" +
    "    if b.n > 40 {\n" +
    "      break\n" +
    "    }\n" +
    "    total = total + 1\n" +
    "  }\n" +
    "  total + xs.count\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 88, "list-records: 39 kept + 49 len")
}

test "list as a record field survives the record dtor (ASan)" {
  val src = "package T\n" + "import Std.Collections\n" + "record Holder {\n" + "  items: List[String]\n" + "}\n" +
    "func makeHolder(): Holder {\n" +
    "  val xs: List[String] = newList()\n" +
    "  xs.add(\"aa\")\n" +
    "  xs.add(\"bbb\")\n" +
    "  Holder(items = xs)\n" +
    "}\n" +
    "func main(): Int {\n" +
    "  val h = makeHolder()\n" +
    "  h.items[0].length + h.items[1].length\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 5, "list-field: 2+3")
}

test "map with scalar keys" {
  val src = "package T\n" + "import Std.Collections\n" + "func main(): Int {\n" + "  val m: Map[Int, Int] = newMap()\n" +
    "  m.add(1, 10)\n" +
    "  m.add(2, 20)\n" +
    "  m.add(1, 11)\n" +
    "  var total = m.count\n" +
    "  if m.containsKey(2) {\n" +
    "    total = total + m[1] + m[2]\n" +
    "  }\n" +
    "  val gone = m.remove(2)\n" +
    "  if gone {\n" +
    "    total = total + m.count\n" +
    "  }\n" +
    "  total\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 34, "map-int: 2+11+20+1")
}

test "map with String keys, mapGet, key iteration (ASan)" {
  val src = "package T\n" + "import Std.Collections\n" + optionDecl() + "func main(): Int {\n" +
    "  val m: Map[String, String] = newMap()\n" +
    "  m.add(\"alpha\", \"one\")\n" +
    "  m.add(\"beta\", \"three\")\n" +
    "  var total = 0\n" +
    "  match mapGet(m, \"alpha\") {\n" +
    "    case Some(v) -> {\n" +
    "      total = total + v.length\n" +
    "    }\n" +
    "    case None -> {\n" +
    "      total = total + 100\n" +
    "    }\n" +
    "  }\n" +
    "  match mapGet(m, \"missing\") {\n" +
    "    case Some(_) -> {\n" +
    "      total = total + 100\n" +
    "    }\n" +
    "    case None -> {\n" +
    "      total = total + 1\n" +
    "    }\n" +
    "  }\n" +
    "  val ks = dictGetKeys(m)\n" +
    "  for k in ks {\n" +
    "    total = total + k.length\n" +
    "  }\n" +
    "  if m.containsKey(\"beta\") {\n" +
    "    total = total + 10\n" +
    "  }\n" +
    "  val removed = m.remove(\"alpha\")\n" +
    "  if removed {\n" +
    "    total = total + m.count\n" +
    "  }\n" +
    "  total + m[\"beta\"].length\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 29, "map-string: 3+1+9+10+1+5")
}

test "mapValues snapshot outlives the map (ASan)" {
  val src = "package T\n" + "import Std.Collections\n" + "func main(): Int {\n" + "  var total = 0\n" +
    "  val vs: List[String] = collect()\n" +
    "  for v in vs {\n" +
    "    total = total + v.length\n" +
    "  }\n" +
    "  total\n" +
    "}\n" +
    "func collect(): List[String] {\n" +
    "  val m: Map[Int, String] = newMap()\n" +
    "  m.add(1, \"aa\")\n" +
    "  m.add(2, \"bbbb\")\n" +
    "  mapValues(m)\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 6, "values-snapshot: 2+4")
}

test "missing map index panics with a named diagnostic" {
  val src = "package T\n" + "import Std.Collections\n" + "func main(): Int {\n" + "  val m: Map[Int, Int] = newMap()\n" +
    "  m.add(1, 10)\n" +
    "  m[2]\n" +
    "}\n"
  val r = compileAndRunWith(src, false)
  assertTrue(r.exitCode != 0, "map-miss: non-zero exit")
}

test "nested lists (ASan)" {
  val src = "package T\n" + "import Std.Collections\n" + "func main(): Int {\n" +
    "  val outer: List[List[Int]] = newList()\n" +
    "  val a = newList[Int]()\n" +
    "  a.add(1)\n" +
    "  a.add(2)\n" +
    "  val b = newList[Int]()\n" +
    "  b.add(39)\n" +
    "  outer.add(a)\n" +
    "  outer.add(b)\n" +
    "  var total = 0\n" +
    "  for inner in outer {\n" +
    "    for x in inner {\n" +
    "      total = total + x\n" +
    "    }\n" +
    "  }\n" +
    "  total\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 42, "nested: 1+2+39")
}

test "list passed to and returned from functions (ASan)" {
  val src = "package T\n" + "import Std.Collections\n" + "func fill(xs: in List[Int], n: Int): Unit {\n" +
    "  var i = 0\n" +
    "  while i < n {\n" +
    "    xs.add(i)\n" +
    "    i = i + 1\n" +
    "  }\n" +
    "}\n" +
    "func total(xs: in List[Int]): Int {\n" +
    "  var sum = 0\n" +
    "  for x in xs {\n" +
    "    sum = sum + x\n" +
    "  }\n" +
    "  sum\n" +
    "}\n" +
    "func main(): Int {\n" +
    "  val xs: List[Int] = newList()\n" +
    "  fill(xs, 10)\n" +
    "  total(xs)\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 45, "fn-boundary: sum 0..9")
}

// `.slice`/`.concat`/`.append` (#6104): never-mutating `slice[T]`
// combinators added for Std.HttpEngine's buffer bookkeeping (the type
// checker's `builtinMember` only defines these three for `TySlice`
// receivers, not `List[T]` — `slice[String]` below, not `List[String]`,
// matches what a real `lyric build`/`lyric test` actually accepts).
// Each returns a FRESH slice (ref-typed elements retained by the new
// slice); the C-level retain/release/OOB-panic contract is covered by
// lyric-rt's own lyric_rt_test.c, so these cases exercise the actual
// codegen call-site wiring through the real
// compileToNativeWithFlags-equivalent pipeline — ASan-checked so a wrong
// retain count on the fresh slice's String elements (over- or
// under-release) fails the run.
test "slice[String].slice returns a fresh subslice, source untouched (ASan)" {
  val src = "package T\n" + "import Std.Collections\n" + "func main(): Int {\n" +
    "  val xs: slice[String] = [\"a\", \"bb\", \"ccc\", \"dddd\", \"eeeee\"]\n" +
    "  val sub = xs.slice(1, 4)\n" +
    "  val subLen = sub.length\n" +
    "  val origLen = xs.length\n" +
    "  val midLen = sub[1].length\n" +
    "  subLen * 20 + origLen * 3 + midLen\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 78, "slice: sub.length=3, xs.length=5 (untouched), sub[1]=\"ccc\".length=3")
}

test "slice[String].concat returns a fresh merged slice, both sources untouched (ASan)" {
  val src = "package T\n" + "import Std.Collections\n" + "func main(): Int {\n" +
    "  val a: slice[String] = [\"a\", \"bb\", \"ccc\"]\n" +
    "  val b: slice[String] = [\"dddd\", \"eeeee\"]\n" +
    "  val merged = a.concat(b)\n" +
    "  val mergedLen = merged.length\n" +
    "  val aLen = a.length\n" +
    "  val bLen = b.length\n" +
    "  val boundaryLen = merged[3].length\n" +
    "  mergedLen * 20 + aLen * 5 + bLen * 3 + boundaryLen\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(
    r.exitCode,
    125,
    "concat: merged.length=5, a.length=3, b.length=2 (both untouched), merged[3]=\"dddd\".length=4"
  )
}

test "slice[String].append returns a fresh extended slice, source untouched (ASan)" {
  val src = "package T\n" + "import Std.Collections\n" + "func main(): Int {\n" +
    "  val xs: slice[String] = [\"a\", \"bb\"]\n" +
    "  val extended = xs.append(\"ccc\")\n" +
    "  val extendedLen = extended.length\n" +
    "  val origLen = xs.length\n" +
    "  val lastLen = extended[2].length\n" +
    "  extendedLen * 20 + origLen * 5 + lastLen\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 73, "append: extended.length=3, xs.length=2 (untouched), extended[2]=\"ccc\".length=3")
}

// A tuple literal takes each component's type from the expected tuple type
// (#7824): `None` in a tuple element of an annotated list, a tuple return
// value or a tuple argument has no type of its own.  The String payloads make
// the ASan run check the tuple and list ownership of each component.
func tuplePairDecls(): String {
  optionDecl() + "func pairLen(p: in (Option[String], Int)): Int {\n" + "  match p {\n" +
    "    case (Some(s), w) -> s.length + w\n" +
    "    case (None, w) -> w\n" +
    "  }\n" +
    "}\n"
}

test "a list literal of tuples holding None against an annotated slice and List (ASan)" {
  val src = "package T\n" + "import Std.Collections\n" + tuplePairDecls() + "func main(): Int {\n" +
    "  val xs: slice[(Option[String], Int)] = [(None, 1), (Some(\"ab\"), 3)]\n" +
    "  val ys: List[(Option[String], Int)] = [(None, 10)]\n" +
    "  ys.add((Some(\"abc\"), 20))\n" +
    "  var t = 0\n" +
    "  for p in xs {\n" +
    "    t = t + pairLen(p)\n" +
    "  }\n" +
    "  for q in ys {\n" +
    "    t = t + pairLen(q)\n" +
    "  }\n" +
    "  t\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 39, "1 + (2+3) + 10 + (3+20)")
}

test "a tuple holding None as a return value, argument, binding and nested tuple (ASan)" {
  val src = "package T\n" + "import Std.Collections\n" + tuplePairDecls() +
    "func noneFirst(w: in Int): (Option[String], Int) {\n" +
    "  (None, w)\n" +
    "}\n" +
    "func pick(useSome: in Bool): (Option[String], Int) {\n" +
    "  if useSome {\n" +
    "    return (Some(\"xyz\"), 1)\n" +
    "  }\n" +
    "  (None, 2)\n" +
    "}\n" +
    "func main(): Int {\n" +
    "  val a = pairLen(noneFirst(4)) + pairLen(pick(true)) + pairLen(pick(false))\n" +
    "  val b = pairLen((None, 5))\n" +
    "  var c: (Option[String], Int) = (Some(\"q\"), 0)\n" +
    "  c = (None, 6)\n" +
    "  val n: ((Option[String], Int), Option[String]) = ((None, 7), None)\n" +
    "  val (inner, tag) = n\n" +
    "  val d = match tag {\n" +
    "    case Some(s) -> s.length\n" +
    "    case None -> 8\n" +
    "  }\n" +
    "  a + b + pairLen(c) + pairLen(inner) + d\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 36, "4 + (3+1) + 2 + 5 + 6 + 7 + 8")
}

// `List.contains` / `List.indexOf` for any element type (#7429, #8167): a
// scalar by value, a `String` by text, a union and a value record
// structurally.  Before, the call fell through to the `String` overload.
test "List contains and indexOf over Long, String, union and record elements (ASan)" {
  val src = "package T\n" + "import Std.Collections\n" + "union Shape {\n  case Dot\n  case Ring(r: Int)\n}\n" +
    "record Pt {\n  x: Int\n  y: Int\n}\n" +
    "func flag(b: Bool): Int {\n  if b {\n    1\n  } else {\n    0\n  }\n}\n" +
    "func main(): Int {\n" +
    "  val ls: List[Long] = newList()\n" +
    "  ls.add(10i64)\n" +
    "  ls.add(20i64)\n" +
    "  val ss: List[String] = newList()\n" +
    "  ss.add(\"a\")\n" +
    "  ss.add(\"bc\")\n" +
    "  val sh: List[Shape] = newList()\n" +
    "  sh.add(Ring(r = 3))\n" +
    "  sh.add(Dot)\n" +
    "  val ps: List[Pt] = newList()\n" +
    "  ps.add(Pt(x = 1, y = 2))\n" +
    "  ps.add(Pt(x = 3, y = 4))\n" +
    "  var code = 0\n" +
    "  code = code + flag(ls.contains(20i64)) * 1\n" +
    "  code = code + flag(ls.contains(30i64)) * 2\n" +
    "  code = code + flag(ss.contains(\"b\" + \"c\")) * 4\n" +
    "  code = code + flag(ss.contains(\"z\")) * 8\n" +
    "  code = code + flag(sh.contains(Ring(r = 3))) * 16\n" +
    "  code = code + flag(sh.contains(Ring(r = 4))) * 32\n" +
    "  code = code + flag(ps.contains(Pt(x = 3, y = 4))) * 64\n" +
    "  code = code + flag(ps.contains(Pt(x = 3, y = 5))) * 128\n" +
    "  code = code + ls.indexOf(20i64) * 256\n" +
    "  code\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  // The exit status keeps only the low byte: 1 + 4 + 16 + 64 = 85; the
  // indexOf term (1 * 256) vanishes there, so it is checked separately.
  assertEqualInt(
    r.exitCode,
    85,
    "contains: 20 yes, 30 no, bc yes, z no, Ring(3) yes, Ring(4) no, Pt(3,4) yes, Pt(3,5) no"
  )
  val idx = "package T\n" + "import Std.Collections\n" + "func main(): Int {\n" + "  val ss: List[String] = newList()\n" +
    "  ss.add(\"a\")\n" +
    "  ss.add(\"bc\")\n" +
    "  ss.indexOf(\"bc\") * 10 + ss.indexOf(\"q\") + 1\n" +
    "}\n"
  val ri = compileAndRunAsan(idx)
  assertEqualInt(ri.exitCode, 10, "indexOf: 1 * 10 + (-1) + 1")
}

// #8330: a method called on a captured `List` inside a lambda.  The free
// variable walk must see the receiver `log` of the dotted callee `log.add`.
test "a lambda calling a method on a captured List and reading its count (#8330, ASan)" {
  val src = "package T\n" + "import Std.Collections\n" + "func main(): Int {\n" +
    "  val log: List[String] = newList()\n" +
    "  val f: () -> Unit = { -> log.add(\"x\") }\n" +
    "  f()\n" +
    "  f()\n" +
    "  val n: () -> Int = { -> log.count }\n" +
    "  n() + 10\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 12, "two adds through the closure, count read through a second closure, plus 10")
}

// #8348: a tuple pattern in a `for` loop over a list of tuples.
test "for (k, v) in a list of tuples destructures each element (#8348, ASan)" {
  val src = "package T\n" + "import Std.Collections\n" + "func main(): Int {\n" +
    "  val ps: List[(Int, String)] = newList()\n" +
    "  ps.add((1, \"aa\"))\n" +
    "  ps.add((2, \"bbb\"))\n" +
    "  var t = 0\n" +
    "  for (k, v) in ps {\n" +
    "    t = t + k * 10 + v.length\n" +
    "  }\n" +
    "  t\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 35, "(1*10+2) + (2*10+3)")
}

// #8167: a `Map` key that is a union, a value record or an array hashes and
// compares by D172's relation, so an equal key built separately finds the entry.
test "Map with union, record and array keys finds an equal key built elsewhere (ASan)" {
  val src = "package T\n" + "import Std.Collections\n" +
    "union Shape {\n  case Dot\n  case Ring(r: Int)\n  case Label(s: String)\n}\n" +
    "record Pt {\n  x: Int\n  y: Int\n}\n" +
    "func flag(b: Bool): Int {\n  if b {\n    1\n  } else {\n    0\n  }\n}\n" +
    "func main(): Int {\n" +
    "  val m: Map[Shape, Int] = newMap()\n" +
    "  m.add(Ring(r = 3), 10)\n" +
    "  m.add(Dot, 20)\n" +
    "  m.add(Label(s = \"a\" + \"b\"), 30)\n" +
    "  m.add(Ring(r = 3), 11)\n" +
    "  val p: Map[Pt, Int] = newMap()\n" +
    "  p.add(Pt(x = 1, y = 2), 5)\n" +
    "  p.add(Pt(x = 1, y = 2), 6)\n" +
    "  p.add(Pt(x = 2, y = 1), 7)\n" +
    "  val a: Map[array[2, Int], Int] = newMap()\n" +
    "  a.add([1, 2], 8)\n" +
    "  a.add([1, 2], 9)\n" +
    "  var code = 0\n" +
    "  code = code + flag(m.count == 3) * 1\n" +
    "  code = code + flag(m[Ring(r = 3)] == 11) * 2\n" +
    "  code = code + flag(m.containsKey(Label(s = \"ab\"))) * 4\n" +
    "  code = code + flag(not m.containsKey(Ring(r = 4))) * 8\n" +
    "  code = code + flag(p.count == 2 and p[Pt(x = 1, y = 2)] == 6 and p[Pt(x = 2, y = 1)] == 7) * 16\n" +
    "  code = code + flag(a.count == 1 and a[[1, 2]] == 9) * 32\n" +
    "  val removed = m.remove(Dot)\n" +
    "  code = code + flag(removed and m.count == 2 and not m.containsKey(Dot)) * 64\n" +
    "  code\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 127, "every lookup, overwrite and removal agrees with structural equality")
}

// #8439: `==` / `!=` on lists compares element by element under D172 (a
// `Double` leaf is equal when `==` holds or both are `NaN`), not by pointer.
test "== on lists compares elements: Double zero and NaN, String, length (ASan)" {
  val src = "package T\n" + "import Std.Collections\n" +
    "func flag(b: Bool): Int {\n  if b {\n    1\n  } else {\n    0\n  }\n}\n" +
    "func nanD(z: in Double): Double = z / z\n" +
    "func doubles(a: in Double, b: in Double): List[Double] {\n" +
    "  val xs: List[Double] = newList()\n  xs.add(a)\n  xs.add(b)\n  xs\n}\n" +
    "func strs(a: in String): List[String] {\n" +
    "  val xs: List[String] = newList()\n  xs.add(a)\n  xs\n}\n" +
    "func main(): Int {\n" +
    "  var code = 0\n" +
    "  code = code + flag(doubles(0.0, 1.5) == doubles(-0.0, 1.5)) * 1\n" +
    "  code = code + flag(not (doubles(0.0, 1.5) != doubles(-0.0, 1.5))) * 2\n" +
    "  code = code + flag(doubles(nanD(0.0), 1.0) == doubles(nanD(0.0), 1.0)) * 4\n" +
    "  code = code + flag(not (doubles(0.0, 1.5) == doubles(0.0, 2.5))) * 8\n" +
    "  code = code + flag(strs(\"a\" + \"b\") == strs(\"ab\")) * 16\n" +
    "  code = code + flag(not (strs(\"a\") == strs(\"b\"))) * 32\n" +
    "  val short: List[Double] = newList()\n" +
    "  short.add(0.0)\n" +
    "  code = code + flag(not (short == doubles(0.0, 1.5))) * 64\n" +
    "  code\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 127, "every list comparison agrees with structural equality")
}

// #8600: `==` / `!=` on maps compares size, keys and values under D172, and a
// record with a list or map field hashes by contents, so it works as a key.
test "== on maps and hashing of list and map fields (ASan)" {
  val src = "package T\n" + "import Std.Collections\n" + optionDecl() +
    "func flag(b: Bool): Int {\n  if b {\n    1\n  } else {\n    0\n  }\n}\n" +
    "func nanD(z: in Double): Double = z / z\n" +
    "func dm(k: in Int, v: in Double): Map[Int, Double] {\n" +
    "  val m: Map[Int, Double] = newMap()\n  m.add(k, v)\n  m\n}\n" +
    "func sm(k: in String, v: in String): Map[String, String] {\n" +
    "  val m: Map[String, String] = newMap()\n  m.add(k, v)\n  m\n}\n" +
    "record Bag {\n  xs: List[Double]\n  m: Map[Int, Double]\n}\n" +
    "func bag(a: in Double): Bag {\n" +
    "  val xs: List[Double] = newList()\n  xs.add(a)\n" +
    "  Bag(xs = xs, m = dm(1, a))\n}\n" +
    "func main(): Int {\n" +
    "  var code = 0\n" +
    "  code = code + flag(dm(1, 0.0) == dm(1, -0.0)) * 1\n" +
    "  code = code + flag(not (dm(1, 0.0) != dm(1, -0.0))) * 2\n" +
    "  code = code + flag(dm(1, nanD(0.0)) == dm(1, nanD(0.0))) * 4\n" +
    "  code = code + flag(not (dm(1, 0.0) == dm(2, 0.0))) * 8\n" +
    "  code = code + flag(not (dm(1, 0.0) == dm(1, 1.0))) * 16\n" +
    "  code = code + flag(sm(\"a\" + \"b\", \"x\" + \"y\") == sm(\"ab\", \"xy\")) * 32\n" +
    "  val two: Map[Int, Double] = dm(1, 0.0)\n  two.add(2, 0.0)\n" +
    "  code = code + flag(not (two == dm(1, 0.0))) * 64\n" +
    "  val keyed: Map[Bag, Int] = newMap()\n  keyed.add(bag(0.0), 7)\n" +
    "  match mapGet(keyed, bag(-0.0)) {\n    case Some(v) -> {\n      code = code + flag(v == 7) * 128\n    }\n    case None -> {\n    }\n  }\n" +
    "  code\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 255, "map equality and content hashing agree with structural equality")
}

// #10732: `==` on a `List` of records, unions, tuples or lists compares the elements structurally.
test "== on lists of records, unions, tuples and lists compares elements (ASan)" {
  val src = "package T\n" + "import Std.Collections\n" + "record P {\n  s: String\n  n: Int\n}\n" +
    "union U {\n  case A(s: String)\n  case B\n}\n" +
    "func ps(s: in String): List[P] {\n  val xs: List[P] = newList()\n  xs.add(P(s = s, n = 1))\n  xs\n}\n" +
    "func us(s: in String): List[U] {\n  val xs: List[U] = newList()\n  xs.add(U.A(s = s))\n  xs.add(U.B)\n  xs\n}\n" +
    "func ts(s: in String): List[(String, Int)] {\n  val xs: List[(String, Int)] = newList()\n  xs.add((s, 2))\n  xs\n}\n" +
    "func ls(s: in String): List[List[String]] {\n  val xs: List[String] = newList()\n  xs.add(s)\n" +
    "  val out_: List[List[String]] = newList()\n  out_.add(xs)\n  out_\n}\n" +
    "func main(): Int {\n  var code = 0\n" +
    "  if ps(\"a\" + \"b\") == ps(\"ab\") and ps(\"a\") != ps(\"b\") {\n    code = code + 1\n  }\n" +
    "  if us(\"a\" + \"b\") == us(\"ab\") and us(\"a\") != us(\"b\") {\n    code = code + 2\n  }\n" +
    "  if ts(\"a\" + \"b\") == ts(\"ab\") and ts(\"a\") != ts(\"b\") {\n    code = code + 4\n  }\n" +
    "  if ls(\"a\" + \"b\") == ls(\"ab\") and ls(\"a\") != ls(\"b\") {\n    code = code + 8\n  }\n" +
    "  code\n}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 15, "list equality is structural for every element type")
}

// #10721: `Set[T]` is the runtime map from `T` with an unread value.
test "Set of Int, String and record members: add, contains, remove, count, clear, for (ASan)" {
  val src = "package T\n" + "import Std.Collections\n" + "import Std.Set\n" + "record Pt {\n  x: Int\n  y: String\n}\n" +
    "func main(): Int {\n" +
    "  val s: Set[Int] = newSet()\n" +
    "  s.add(3)\n  s.add(4)\n  s.add(3)\n" +
    "  var code = 0\n" +
    "  if s.count == 2 and s.contains(3) and not s.contains(5) {\n    code = code + 1\n  }\n" +
    "  if s.remove(3) and not s.remove(3) and s.count == 1 {\n    code = code + 2\n  }\n" +
    "  var sum = 0\n" +
    "  for x in s {\n    sum = sum + x\n  }\n" +
    "  if sum == 4 {\n    code = code + 4\n  }\n" +
    "  s.clear()\n" +
    "  if s.count == 0 and not s.contains(4) {\n    code = code + 8\n  }\n" +
    "  val names: Set[String] = newSet()\n" +
    "  names.add(\"a\" + \"b\")\n  names.add(\"ab\")\n" +
    "  if names.count == 1 and names.contains(\"a\" + \"b\") {\n    code = code + 16\n  }\n" +
    "  val pts: Set[Pt] = newSet()\n" +
    "  pts.add(Pt(x = 1, y = \"p\"))\n  pts.add(Pt(x = 1, y = \"p\"))\n  pts.add(Pt(x = 2, y = \"q\"))\n" +
    "  if pts.count == 2 and pts.contains(Pt(x = 2, y = \"q\")) {\n    code = code + 32\n  }\n" +
    "  var n = 0\n" +
    "  for p in pts {\n    n = n + p.x\n  }\n" +
    "  if n == 3 {\n    code = code + 64\n  }\n" +
    "  code\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 127, "set members behave as on dotnet")
}

test "Std.Set functions, set equality and sets inside records (ASan)" {
  val src = "package T\n" + "import Std.Collections\n" + "import Std.Set\n" + "record Bag {\n  s: Set[String]\n}\n" +
    "func set2(a: in String, b: in String): Set[String] {\n" +
    "  val s: Set[String] = newSet()\n  setAdd(s, a)\n  setAdd(s, b)\n  s\n}\n" +
    "func main(): Int {\n" +
    "  var code = 0\n" +
    "  val a = set2(\"x\", \"y\")\n  val b = set2(\"y\", \"x\")\n  val c = set2(\"y\", \"z\")\n" +
    "  if a == b and a != c {\n    code = code + 1\n  }\n" +
    "  if setSize(setUnion(a, c)) == 3 and setSize(setIntersection(a, c)) == 1 and setSize(setDifference(a, c)) == 1 {\n" +
    "    code = code + 2\n  }\n" +
    "  if setEquals(a, b) and not setEquals(a, c) and setIsSubset(a, setUnion(a, c)) {\n    code = code + 4\n  }\n" +
    "  val xs = setToSlice(a)\n" +
    "  if xs.length == 2 and setSize(setFromSlice(xs)) == 2 {\n    code = code + 8\n  }\n" +
    "  if Bag(s = a) == Bag(s = b) and Bag(s = a) != Bag(s = c) {\n    code = code + 16\n  }\n" +
    "  val bags: Set[Bag] = newSet()\n  bags.add(Bag(s = a))\n" +
    "  if bags.contains(Bag(s = b)) and not bags.contains(Bag(s = c)) {\n    code = code + 32\n  }\n" +
    "  code\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 63, "set algebra, equality and hashing")
}

test "Double keys: both zeros and every NaN are one Map key and Set member (ASan)" {
  val src = "package T\n" + "import Std.Collections\n" + "import Std.Set\n" + "func nan(z: in Double): Double = z / z\n" +
    "func main(): Int {\n" +
    "  var code = 0\n" +
    "  val s: Set[Double] = newSet()\n" +
    "  s.add(0.0)\n  s.add(-0.0)\n  s.add(nan(0.0))\n  s.add(nan(0.0))\n" +
    "  if s.count == 2 and s.contains(-0.0) and s.contains(nan(0.0)) {\n    code = code + 1\n  }\n" +
    "  val m: Map[Double, Int] = newMap()\n" +
    "  m.add(0.0, 1)\n  m.add(-0.0, 2)\n  m.add(nan(0.0), 3)\n" +
    "  if m.count == 2 and m[0.0] == 2 and m[nan(0.0)] == 3 {\n    code = code + 2\n  }\n" +
    "  code\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 3, "float keys follow D172")
}

test "Float keys follow D172, and a for over a Set walks the members it started with (ASan)" {
  val src = "package T\n" + "import Std.Collections\n" + "import Std.Set\n" +
    "func nan(z: in Float): Float = z / z\n" +
    "func main(): Int {\n" +
    "  var code = 0\n" +
    "  val z: Float = 0.0\n" +
    "  val s: Set[Float] = newSet()\n" +
    "  s.add(z)\n  s.add(-z)\n  s.add(nan(z))\n  s.add(nan(z))\n" +
    "  if s.count == 2 and s.contains(-z) and s.contains(nan(z)) {\n    code = code + 1\n  }\n" +
    "  val names: Set[String] = newSet()\n" +
    "  names.add(\"a\" + \"b\")\n  names.add(\"c\" + \"d\")\n" +
    "  var seen = 0\n" +
    "  for n in names {\n    names.remove(n)\n    names.add(n + n)\n    seen = seen + 1\n  }\n" +
    "  if seen == 2 and names.count == 2 and names.contains(\"abab\") {\n    code = code + 2\n  }\n" +
    "  code\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 3, "float keys and snapshot iteration")
}
