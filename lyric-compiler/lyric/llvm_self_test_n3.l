//! llvm_self_test_n3.l — end-to-end self-test for N3.2 interface vtable
//! dispatch on the native (LLVM) backend.  Parses small programs with
//! `interface` / `impl` declarations, builds them through the native bridge pipeline
//! , clang-compiles against `lyric-rt/build/lyric_rt.a`,
//! runs the binary, and asserts its exit code / stdout.  The ARC cases
//! build with `-fsanitize=address` (LeakSanitizer on), so a leaked or
//! double-released interface box or implementing object fails the run.
//!
//! Requires `clang` on PATH and a built runtime (`make -C lyric-rt`).
//! Run via native `lyric test` with LYRIC_LOAD_COMPILER=1:
//!   make -C lyric-rt && LYRIC_LOAD_COMPILER=1 lyric test lyric-compiler/lyric/llvm_self_test_n3.l
@test_module
package Lyric.LlvmSelfTestN3

import Std.Core
import Std.Collections
import Std.Testing
import Std.File as File
import Std.Path as Path
import Std.Process as Process
import Std.Environment as Environment
import Std.String as Str
import Std.Uuid as Uuid
import Lyric.Emitter as Emitter
import Lyric.LlvmBridge

// ─────────────────────────────────────────────────────────────────────────────
// Harness (mirrors llvm_heap_self_test.l): compile source to a native binary
// (optionally under ASan) and run it.
// ─────────────────────────────────────────────────────────────────────────────
record RunOutcome {
  exitCode: Int
  stdout: String
}

func compileAndRunWith(source: in String, sanitize: in Bool): RunOutcome {
  val stdlib = Emitter.findStdlibSourcesNative()
  val dir = nativeScratchDir("lyric-llvm-n3-selftest")
  val stem = Path.join(dir, "t_" + Uuid.uuidToString(Uuid.newUuid()))
  val flags: List[String] = newList()
  if sanitize {
    flags.add("-fsanitize=address")
  }
  if not compileToNativeWithFlags(source, stem, stdlib, "", "0", flags, newList(), "", true) {
    panic("native compilation failed for:\n" + source)
  }
  val noArgs: List[String] = newList()
  match Process.runCapture(stem, noArgs, 60000) {
    case Ok(res) -> RunOutcome(exitCode = nativeExitStatus(res.exitCode), stdout = res.stdout)
    case Err(e) -> panic("binary could not be started: " + e)
  }
}

func compileAndRun(source: in String): RunOutcome {
  compileAndRunWith(source, false)
}

func compileAndRunAsan(source: in String): RunOutcome {
  compileAndRunWith(source, true)
}

// ─────────────────────────────────────────────────────────────────────────────
// Cases.
// ─────────────────────────────────────────────────────────────────────────────
test "interface dispatch: nullary method through an interface-typed param" {
  val src = "package T\n" + "interface Shape {\n  func area(): Int\n}\n" + "record Square {\n  s: Int\n}\n" +
    "impl Shape for Square {\n  func area(): Int {\n    self.s * self.s\n  }\n}\n" +
    "func describe(x: in Shape): Int {\n  x.area()\n}\n" +
    "func main(): Int {\n  describe(Square(s = 6))\n}\n"
  val r = compileAndRun(src)
  assertEqualInt(r.exitCode, 36, "6*6 through Shape.area")
}

test "interface dispatch: method argument is passed to the impl" {
  val src = "package T\n" + "interface Adder {\n  func addTo(x: Int): Int\n}\n" + "record Base {\n  b: Int\n}\n" +
    "impl Adder for Base {\n  func addTo(x: Int): Int {\n    self.b + x\n  }\n}\n" +
    "func run(a: in Adder): Int {\n  a.addTo(5)\n}\n" +
    "func main(): Int {\n  run(Base(b = 37))\n}\n"
  val r = compileAndRun(src)
  assertEqualInt(r.exitCode, 42, "37 + 5 through Adder.addTo")
}

test "interface dispatch: polymorphism selects the right vtable" {
  val src = "package T\n" + "interface Speaker {\n  func speak(): Int\n}\n" + "record Dog {\n  id: Int\n}\n" +
    "record Cat {\n  id: Int\n}\n" +
    "impl Speaker for Dog {\n  func speak(): Int {\n    self.id + 10\n  }\n}\n" +
    "impl Speaker for Cat {\n  func speak(): Int {\n    self.id + 20\n  }\n}\n" +
    "func voice(s: in Speaker): Int {\n  s.speak()\n}\n" +
    "func main(): Int {\n  voice(Dog(id = 1)) + voice(Cat(id = 3))\n}\n"
  val r = compileAndRun(src)
  assertEqualInt(r.exitCode, 34, "Dog(1)->11 + Cat(3)->23")
}

test "interface dispatch: upcast at a return position" {
  val src = "package T\n" + "interface Shape {\n  func area(): Int\n}\n" + "record Sq {\n  s: Int\n}\n" +
    "impl Shape for Sq {\n  func area(): Int {\n    self.s * self.s\n  }\n}\n" +
    "func makeShape(n: in Int): Shape {\n  Sq(s = n)\n}\n" +
    "func main(): Int {\n  val sh = makeShape(7)\n  sh.area()\n}\n"
  val r = compileAndRun(src)
  assertEqualInt(r.exitCode, 49, "7*7 via returned Shape")
}

test "interface dispatch: String-returning method prints" {
  val src = "package T\n" + "interface Named {\n  func label(): String\n}\n" + "record Person {\n  name: String\n}\n" +
    "impl Named for Person {\n  func label(): String {\n    self.name\n  }\n}\n" +
    "func show(n: in Named): Unit {\n  println(n.label())\n}\n" +
    "func main(): Unit {\n  show(Person(name = \"ivy\"))\n}\n"
  val r = compileAndRun(src)
  assertEqualInt(r.exitCode, 0, "String-returning dispatch exit")
  assertEqual(r.stdout, "ivy\n", "String-returning dispatch stdout")
}

// ── ARC: the interface box owns the implementing object (ASan-clean) ──────────
test "interface ARC: box releases its object under ASan" {
  val src = "package T\n" + "interface Named {\n  func first(): String\n}\n" +
    "record Person {\n  name: String\n  tag: String\n}\n" +
    "impl Named for Person {\n  func first(): String {\n    self.name\n  }\n}\n" +
    "func consume(n: in Named): Int {\n  n.first().length\n}\n" +
    "func main(): Int {\n  consume(Person(name = \"abc\", tag = \"xyz\")) - 3\n}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 0, "no leak / double-free through interface box")
}

test "interface ARC: many upcasts in a loop stay leak-free under ASan" {
  val src = "package T\n" + "interface Counter {\n  func value(): Int\n}\n" + "record Box {\n  n: Int\n}\n" +
    "impl Counter for Box {\n  func value(): Int {\n    self.n\n  }\n}\n" +
    "func total(c: in Counter): Int {\n  c.value()\n}\n" +
    "func main(): Int {\n" +
    "  var sum = 0\n" +
    "  var i = 0\n" +
    "  while i < 50 {\n    sum = sum + total(Box(n = i))\n    i = i + 1\n  }\n" +
    "  sum - 1225\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 0, "50 upcasts leak-free; sum 0..49 == 1225")
}

// A Unit-returning interface method exercises the `void` ABI branch of
// lowerIfaceDispatch (distinct from the value-returning path) (#4901).
test "interface dispatch: Unit-returning method (void ABI)" {
  val src = "package T\n" + "interface Sink {\n  func emit(): Unit\n}\n" + "record Logger {\n  tag: String\n}\n" +
    "impl Sink for Logger {\n  func emit(): Unit {\n    println(self.tag)\n  }\n}\n" +
    "func drive(s: in Sink): Unit {\n  s.emit()\n}\n" +
    "func main(): Unit {\n  drive(Logger(tag = \"tick\"))\n}\n"
  val r = compileAndRun(src)
  assertEqualInt(r.exitCode, 0, "Unit-returning dispatch exit")
  assertEqual(r.stdout, "tick\n", "Unit-returning dispatch side effect")
}

// One record implementing two interfaces verifies the `<recordIr>|<ifaceKey>`
// vtable keying registers and selects two separate vtables (#4902).
test "interface dispatch: one record implementing two interfaces" {
  val src = "package T\n" + "interface Area {\n  func area(): Int\n}\n" +
    "interface Perimeter {\n  func perimeter(): Int\n}\n" +
    "record Rect {\n  w: Int\n  h: Int\n}\n" +
    "impl Area for Rect {\n  func area(): Int {\n    self.w * self.h\n  }\n}\n" +
    "impl Perimeter for Rect {\n  func perimeter(): Int {\n    (self.w + self.h) * 2\n  }\n}\n" +
    "func asArea(a: in Area): Int {\n  a.area()\n}\n" +
    "func asPerimeter(p: in Perimeter): Int {\n  p.perimeter()\n}\n" +
    "func main(): Int {\n  asArea(Rect(w = 4, h = 5)) + asPerimeter(Rect(w = 4, h = 5))\n}\n"
  val r = compileAndRun(src)
  assertEqualInt(r.exitCode, 38, "area 20 + perimeter 18")
}

// An interface-typed record field exercises the field-position upcast in
// coerceTo (the concrete record is boxed at construction) and stores the box
// as a ref field of the outer record; ASan proves the outer record's dtor
// releases the box, which in turn releases the implementing object (#4917).
test "interface ARC: interface stored in a record field under ASan" {
  val src = "package T\n" + "interface Shape {\n  func area(): Int\n}\n" + "record Circle {\n  r: Int\n}\n" +
    "impl Shape for Circle {\n  func area(): Int {\n    self.r * self.r\n  }\n}\n" +
    "record Holder {\n  shape: Shape\n  label: String\n}\n" +
    "func main(): Int {\n" +
    "  val h = Holder(shape = Circle(r = 7), label = \"c\")\n" +
    "  h.shape.area() - 49\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 0, "field-position upcast + box-as-field leak-free")
}

// ── By-value implementers (#8010) ────────────────────────────────────────────
// A record with only by-value fields stays a struct value when it implements
// an interface: an upcast copies it into a `__box<R>` the interface value
// owns, and each vtable slot is a thunk that reads it back out.  ASan proves
// every box is freed exactly once.
func vec3Source(): String {
  "package T\n" +
    "interface Show {\n  func sum(): Double\n  func scaled(k: Double): Self\n  func dot(o: Self): Double\n}\n" +
    "record Vec3 {\n  x: Double\n  y: Double\n  z: Double\n}\n" +
    "impl Show for Vec3 {\n" +
    "  func sum(): Double {\n    self.x + self.y + self.z\n  }\n" +
    "  func scaled(k: Double): Vec3 {\n    Vec3(x = self.x * k, y = self.y * k, z = self.z * k)\n  }\n" +
    "  func dot(o: Vec3): Double {\n    self.x * o.x + self.y * o.y + self.z * o.z\n  }\n" +
    "}\n"
}

test "by-value implementer: methods through the interface under ASan" {
  val src = vec3Source() + "func total(s: in Show): Double {\n  s.sum()\n}\n" +
    "func main(): Int {\n  val v = Vec3(x = 1.0, y = 2.0, z = 3.0)\n  (total(v) + v.sum()).toInt() - 12\n}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 0, "6 through Show + 6 directly")
}

test "by-value implementer: a Self result and a Self argument through the interface under ASan" {
  val src = vec3Source() + "func twice(s: in Show): Double {\n  val d = s.scaled(2.0)\n  d.sum()\n}\n" +
    "func selfDot(s: in Show): Double {\n  s.dot(s)\n}\n" +
    "func main(): Int {\n  val v = Vec3(x = 1.0, y = 2.0, z = 3.0)\n  (twice(v) + selfDot(v)).toInt() - 26\n}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 0, "scaled sum 12 + dot 14")
}

test "by-value implementer: many upcasts in a loop under ASan" {
  val src = vec3Source() + "func total(s: in Show): Double {\n  s.sum()\n}\n" + "func main(): Int {\n" +
    "  var acc: Double = 0.0\n" +
    "  var i = 0\n" +
    "  while i < 200 {\n" +
    "    acc = acc + total(Vec3(x = 1.0, y = 0.0, z = 0.0))\n" +
    "    i = i + 1\n" +
    "  }\n" +
    "  acc.toInt() - 200\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 0, "200 upcasts, each box freed")
}

test "by-value implementer: an interface value outlives the record it was made from under ASan" {
  val src = vec3Source() + "record Held {\n  a: Show\n  b: Show\n}\n" + "func make(n: in Double): Show {\n" +
    "  val v = Vec3(x = n, y = n, z = n)\n" +
    "  v\n" +
    "}\n" +
    "func hold(): Held {\n  Held(a = make(1.0), b = make(2.0))\n}\n" +
    "func main(): Int {\n" +
    "  val h = hold()\n" +
    "  (h.a.sum() + h.b.sum()).toInt() - 9\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 0, "3 + 6 read through boxes held by a record")
}

test "an interface method with type parameters of its own, on by-value implementers (N0007, ASan)" {
  val src = "package T\n" + "interface Mapper {\n" + "  func map[U](self: in Self, d: in U): U\n" +
    "  func twice[U](self: in Self, a: in U, b: in U): Int\n" +
    "  func plain(self: in Self): Int\n" +
    "}\n" +
    "record P {\n  n: Int\n}\n" +
    "record Q {\n  a: Int\n  b: Int\n}\n" +
    "impl Mapper for P {\n" +
    "  func map[U](self: in P, d: in U): U = d\n" +
    "  func twice[U](self: in P, a: in U, b: in U): Int = self.n * 2\n" +
    "  func plain(self: in P): Int = self.n\n" +
    "}\n" +
    "impl Mapper for Q {\n" +
    "  func map[U](self: in Q, d: in U): U = d\n" +
    "  func twice[U](self: in Q, a: in U, b: in U): Int = self.a + self.b\n" +
    "  func plain(self: in Q): Int = self.a\n" +
    "}\n" +
    "func viaInt(m: in Mapper): Int = m.map(5)\n" +
    "func viaString(m: in Mapper): String = m.map[String](\"x\")\n" +
    "func both(m: in Mapper): Int = m.twice(1, 2) + m.twice(\"a\", \"b\") + m.plain()\n" +
    "func main(): Int {\n" +
    "  viaInt(P(n = 1)) + viaInt(Q(a = 2, b = 3)) + both(P(n = 4)) + both(Q(a = 2, b = 3)) + viaString(P(n = 1)).length\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 43, "5 + 5 + 20 + 12 + 1, every slot reached through its thunk, leak-free")
}

test "a protected type upcast to an interface is called through the vtable, under its lock (ASan)" {
  val src = "package T\n" + "interface Tally {\n" + "  func bump(self: in Self, by: in Int): Int\n" +
    "  func total(self: in Self): Int\n" +
    "}\n" +
    "protected type Counter {\n  var n: Int = 0\n}\n" +
    "impl Tally for Counter {\n" +
    "  func bump(self: in Counter, by: in Int): Int {\n    n = n + by\n    n\n  }\n" +
    "  func total(self: in Counter): Int = n\n" +
    "}\n" +
    "func drive(t: in Tally): Int {\n  val a = t.bump(3)\n  val b = t.bump(4)\n  a * 100 + b * 10 + t.total()\n}\n" +
    "func main(): Int {\n  val c = Counter()\n  drive(c)\n}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, (3 * 100 + 7 * 10 + 7) % 256, "3, then 7, then total 7 through the interface, leak-free")
}

test "a generic interface method that takes and returns the bare Self, on heap and by-value implementers (#9551, ASan)" {
  val src = "package T\n" + "interface Pairing {\n" + "  func pair[U](self: in Self, other: in Self, tag: in U): Int\n" +
    "  func echo[U](self: in Self, tag: in U): Self\n" +
    "  func weight(self: in Self): Int\n" +
    "}\n" +
    "ref record Cell {\n  var w: Int\n}\n" +
    "record Val {\n  v: Int\n}\n" +
    "impl Pairing for Cell {\n" +
    "  func pair[U](self: in Cell, other: in Cell, tag: in U): Int = self.w * 10 + other.w\n" +
    "  func echo[U](self: in Cell, tag: in U): Cell = Cell(w = self.w + 1)\n" +
    "  func weight(self: in Cell): Int = self.w\n" +
    "}\n" +
    "impl Pairing for Val {\n" +
    "  func pair[U](self: in Val, other: in Val, tag: in U): Int = self.v * 10 + other.v\n" +
    "  func echo[U](self: in Val, tag: in U): Val = Val(v = self.v + 1)\n" +
    "  func weight(self: in Val): Int = self.v\n" +
    "}\n" +
    "func run(p: in Pairing, q: in Pairing): Int = p.pair(q, 7) + p.pair(q, \"s\")\n" +
    "func again(p: in Pairing): Int = p.echo(1).weight()\n" +
    "func main(): Int {\n  run(Cell(w = 2), Cell(w = 3)) + run(Val(v = 1), Val(v = 4)) + again(Cell(w = 5)) + again(Val(v = 7))\n}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(
    r.exitCode,
    88,
    "46 + 28 + 6 + 8, every Self argument unboxed and every Self result reboxed, leak-free"
  )
}
