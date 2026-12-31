//! llvm_inout_self_test.l — end-to-end self-test for `out`/`inout`
//! function-parameter lowering in `Lyric.LlvmCodegen` (N9.6, #6794,
//! unblocks #6808).
//!
//! Before this fix, `lowerFunctionEnv` panicked unconditionally on any
//! `out`/`inout` parameter for `--target native`. The fix synthesizes an
//! implicit pointer parameter for each `out`/`inout` parameter — the
//! ADDRESS of the caller's storage cell rather than a copy of its value —
//! with no separate alloca on the callee side: every local read
//! (`loadLocal`) and write (`lowerAssign`/`lowerFieldAssign`) already
//! treats `ctx.varSlots[name]` as a bare pointer-to-declared-type SSA
//! value (exactly what an `alloca` produces), so binding the parameter
//! name directly to the incoming pointer makes every read/write alias the
//! CALLER's cell — true reference semantics, matching the MSIL backend's
//! `MByRef` and the JVM backend's boxed-cell by-ref lowering. See
//! `lowerFunctionEnv`'s and `lowerByRefArg`'s doc comments in
//! `llvm_codegen.l` for the full ARC reasoning (04-arc-design.md Rules
//! 3-5 apply unchanged: a write through the by-ref cell runs through the
//! ordinary retain-new/release-old assignment path exactly as a direct
//! `x = newVal` at the caller site would, and the callee never retains on
//! entry or releases on exit since it never owns the pointed-to value).
//!
//! Covered (verified against a real `--target native` build + run, ARC
//! cases under `-fsanitize=address`):
//!   - a scalar `Int` `inout` parameter mutated across repeated calls
//!     (the general "thread an evolving value through a loop" idiom
//!     #6794 cites as the motivating use case);
//!   - an `out Int` parameter that is write-only from the caller's
//!     perspective (T0086 definite-assignment is a type-checker concern;
//!     codegen lowers `out` and `inout` identically — see the doc
//!     comment on `lowerFunctionEnv`);
//!   - two independent `inout` parameters mutated in one call;
//!   - the exact `ref record St { var n: Int }` / `func bump(s: inout St)`
//!     repro from #6808's own writeup, called twice;
//!   - `inout` mutating a STRING field (ARC-managed: retain-new/
//!     release-old on every reassignment) across a churn loop;
//!   - `inout` mutating a record field that itself holds an ARC-managed
//!     value, AND being reassigned to a wholly fresh record value
//!     partway through a loop (old record released, new one retained);
//!   - chained `inout` forwarding: a parameter received `inout` is
//!     forwarded unchanged to another `inout` call one level down — the
//!     exact shape `Std.HttpEngine`'s H2 frame-dispatch chain
//!     (`dispatchFrame` -> per-frame-type handlers -> nested mutators)
//!     uses pervasively;
//!   - an `inout` argument that is a nested record FIELD access
//!     (`o.inner.count`), not a bare local;
//!   - a loud, named diagnostic (never a silent miscompile) for a by-ref
//!     argument codegen does not address (a list-index expression; an
//!     array element is copied in and out by the middle end, D179, and
//!     a `List` element is not a place, T0085);
//!   - `out`/`inout` `String` and record parameters of an interface
//!     method called through the interface, on a heap implementer and a
//!     by-value one (through its vtable thunk), under ASan (#8183);
//!   - one value passed both as a borrowed `in` argument or receiver and
//!     as the by-ref place of the same call (`swap(k, k)`, `k.swapD(k)`,
//!     `k.swapI(k)` through an interface, a generic `swapG(k, k)`): the
//!     borrow is retained for the call, so the callee's write cannot free
//!     what it still reads, under ASan;
//!   - an `out`/`inout` `Self` parameter of an interface method called
//!     through an interface value, on a heap and a by-value implementer, under
//!     ASan (#8252); `N0023`, positioned at the argument, when the argument
//!     is a place of another type than the interface;
//!   - a variable a closure captures, passed by reference from inside the
//!     closure, is written through to the one variable (#10539), as are a
//!     closure-local variable and a field of a captured record;
//!   - `out`/`inout` `String` and record parameters of protected-type
//!     entries, funcs and interface impls, and a protected object passed
//!     as the by-ref place of its own entry (`c.replace(c)`: the receiver
//!     is retained for the call, so the wrapper's unlock never reads freed
//!     memory), under ASan (#8184).
//!
//! Deferred (out of scope for this slice — loud diagnostics, not silent
//! miscompiles): `out`/`inout` on an `extern func` C-ABI declaration;
//! `out`/`inout` on an async function's parameter (a suspended coroutine
//! cannot safely hold a pointer into caller-frame storage across a suspend
//! point); a by-ref argument that is a qualified module-level path.
//!
//! Requires `clang` on PATH and a built runtime (`make -C lyric-rt`).
//! Run via native `lyric test` with LYRIC_LOAD_COMPILER=1:
//!   make -C lyric-rt && LYRIC_LOAD_COMPILER=1 lyric test lyric-compiler/lyric/llvm_inout_self_test.l
@test_module
package Lyric.LlvmInoutSelfTest

import Std.Core
import Std.Collections
import Std.Testing
import Std.File as File
import Std.Path as Path
import Std.Process as Process
import Std.Environment as Environment
import Std.Uuid as Uuid
import Lyric.Lexer
import Lyric.Emitter as Emitter
import Lyric.LlvmBridge

// ─────────────────────────────────────────────────────────────────────────────
// Harness (mirrors llvm_heap_self_test.l).
// ─────────────────────────────────────────────────────────────────────────────
record RunOutcome {
  exitCode: Int
  stdout: String
}

func compileAndRunWith(source: in String, sanitize: in Bool): RunOutcome {
  val stdlib = Emitter.findStdlibSourcesNative()
  if stdlib.count == 0 {
    panic("native stdlib sources not found (run from the repo root or set LYRIC_STD_PATH)")
  }
  val dir = nativeScratchDir("lyric-llvm-inout-selftest")
  val stem = Path.join(dir, "t_" + Uuid.uuidToString(Uuid.newUuid()))
  val flags: List[String] = newList()
  if sanitize {
    flags.add("-fsanitize=address")
  }
  if not compileToNativeWithFlags(source, stem, stdlib, "", "0", flags, newList(), "", true) {
    panic("native compilation failed for an inout self-test program")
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

/// ASan+LSan build: leaks, use-after-free, and double-free all exit
/// non-zero, so `exitCode == 0` verifies the emitted ARC protocol around
/// the by-ref alias.
func compileAndRunAsan(source: in String): RunOutcome {
  compileAndRunWith(source, true)
}

/// Compile only, for the diagnostic cases: the front end's diagnostics (the type and mode checks) are read
/// through `checkSourceTypesNative`, a codegen refusal through the contained `emit` diagnostic, and either is
/// raised as a panic with its text so `assertPanicsWith` can match the code and message.
func codegenOnly(source: in String): Unit {
  val dir = nativeScratchDir("lyric-llvm-inout-diag")
  val noDefines: List[String] = newList()
  val req = Emitter.EmitRequest(
    source = source,
    assemblyName = "InoutDiag",
    outputPath = Path.join(dir, "t_" + Uuid.uuidToString(Uuid.newUuid())),
    target = Emitter.Native,
    packageVersion = "",
    defines = noDefines,
    path = "",
    contractsEnabled = true
  )
  val checked = checkSourceTypesNative(
    source,
    Emitter.findStdlibSourcesNative(),
    "",
    noDefines,
    "",
    noDefines,
    noDefines
  )
  if checked.count > 0 {
    var text = ""
    for ld in checked {
      match ld.diagnostic.severity {
        case DiagError -> {
          text = text + "error[" + ld.diagnostic.code + "]: " + ld.diagnostic.message + "\n"
        }
        case _ -> ()
      }
    }
    if text.length > 0 {
      panic(text)
    }
  }
  val result = Emitter.emit(req)
  match result.outputPath {
    case Some(_) -> ()
    case None -> {
      var text = ""
      for d in result.diagnostics {
        text = text + d.message + "\n"
      }
      panic(text)
    }
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Scalars.
// ─────────────────────────────────────────────────────────────────────────────
test "inout Int mutated across repeated calls" {
  val src = "package T\n" + "func incr(x: inout Int): Unit {\n" + "  x = x + 1\n" + "}\n" + "func main(): Int {\n" +
    "  var n = 5\n" +
    "  incr(n)\n" +
    "  incr(n)\n" +
    "  incr(n)\n" +
    "  n\n" +
    "}\n"
  val r = compileAndRun(src)
  assertEqualInt(r.exitCode, 8, "inout Int loop")
}

test "out Int parameter is written by the callee" {
  val src = "package T\n" + "func setTo(x: out Int, v: in Int): Unit {\n" + "  x = v\n" + "}\n" + "func main(): Int {\n" +
    "  var m = 0\n" +
    "  setTo(m, 100)\n" +
    "  m\n" +
    "}\n"
  val r = compileAndRun(src)
  assertEqualInt(r.exitCode, 100, "out Int write")
}

test "two independent inout parameters mutated in one call" {
  val src = "package T\n" + "func addAll(a: inout Int, b: inout Int): Unit {\n" + "  a = a + b\n" + "  b = b * 2\n" +
    "}\n" +
    "func main(): Int {\n" +
    "  var a = 10\n" +
    "  var b = 7\n" +
    "  addAll(a, b)\n" +
    "  a + b\n" +
    "}\n"
  val r = compileAndRun(src)
  assertEqualInt(r.exitCode, 31, "two inout params: a=17, b=14")
}

test "chained inout forwarding through a nested call" {
  val src = "package T\n" + "func inner(x: inout Int): Unit {\n" + "  x = x * 2\n" + "}\n" +
    "func outer(x: inout Int): Unit {\n" +
    "  inner(x)\n" +
    "}\n" +
    "func main(): Int {\n" +
    "  var v = 3\n" +
    "  outer(v)\n" +
    "  outer(v)\n" +
    "  v\n" +
    "}\n"
  val r = compileAndRun(src)
  assertEqualInt(r.exitCode, 12, "chained inout doubles v twice: 3 -> 6 -> 12")
}

// ─────────────────────────────────────────────────────────────────────────────
// Records (#6808's own minimal repro, plus a nested field target).
// ─────────────────────────────────────────────────────────────────────────────
test "inout record field mutation (#6808 repro)" {
  val src = "package T\n" + "record St {\n" + "  var n: Int\n" + "}\n" + "func bump(s: inout St): Unit {\n" +
    "  s.n = s.n + 1\n" +
    "}\n" +
    "func main(): Int {\n" +
    "  var st = St(n = 0)\n" +
    "  bump(st)\n" +
    "  bump(st)\n" +
    "  st.n\n" +
    "}\n"
  val r = compileAndRun(src)
  assertEqualInt(r.exitCode, 2, "#6808 repro: bump(st) twice")
}

test "inout argument is a nested record field access" {
  val src = "package T\n" + "record Inner {\n" + "  var count: Int\n" + "}\n" + "record Outer {\n" + "  inner: Inner\n" +
    "}\n" +
    "func bumpInner(c: inout Int): Unit {\n" +
    "  c = c + 1\n" +
    "}\n" +
    "func main(): Int {\n" +
    "  val o = Outer(inner = Inner(count = 0))\n" +
    "  bumpInner(o.inner.count)\n" +
    "  bumpInner(o.inner.count)\n" +
    "  bumpInner(o.inner.count)\n" +
    "  o.inner.count\n" +
    "}\n"
  val r = compileAndRun(src)
  assertEqualInt(r.exitCode, 3, "nested field inout target")
}

// ─────────────────────────────────────────────────────────────────────────────
// ARC: reference-typed values behind a by-ref alias.
// ─────────────────────────────────────────────────────────────────────────────
test "arc: inout String field reassignment churn is leak-free" {
  val src = "package T\n" + "func setStr(s: inout String, v: in String): Unit {\n" + "  s = v\n" + "}\n" +
    "func main(): Int {\n" +
    "  var s = \"hello\"\n" +
    "  var i = 0\n" +
    "  while i < 3000 {\n" +
    "    setStr(s, \"value-\" + i.toString())\n" +
    "    i = i + 1\n" +
    "  }\n" +
    "  if s.length > 3 {\n" +
    "    0\n" +
    "  } else {\n" +
    "    1\n" +
    "  }\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 0, "inout String churn leak-free (ASan)")
}

test "arc: inout record with a ref-typed field, mutated and wholesale-replaced" {
  val src = "package T\n" + "record St {\n" + "  var tag: String\n" + "}\n" + "func bump(s: inout St): Unit {\n" +
    "  s.tag = s.tag + \"!\"\n" +
    "}\n" +
    "func replaceRec(s: inout St): Unit {\n" +
    "  s = St(tag = \"fresh\")\n" +
    "}\n" +
    "func main(): Int {\n" +
    "  var st = St(tag = \"a\")\n" +
    "  var i = 0\n" +
    "  while i < 2000 {\n" +
    "    bump(st)\n" +
    "    if i % 400 == 0 {\n" +
    "      replaceRec(st)\n" +
    "    }\n" +
    "    i = i + 1\n" +
    "  }\n" +
    "  if st.tag.length > 0 {\n" +
    "    0\n" +
    "  } else {\n" +
    "    1\n" +
    "  }\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 0, "inout record field mutation + wholesale replace leak-free (ASan)")
}

// ─────────────────────────────────────────────────────────────────────────────
// Scope cut: a loud diagnostic for an unsupported by-ref argument shape.
// ─────────────────────────────────────────────────────────────────────────────
test "an index-expression out/inout argument is a loud diagnostic, not a miscompile" {
  val src = "package T\n" + "import Std.Collections\n" + "func bump(x: inout Int): Unit {\n" + "  x = x + 1\n" + "}\n" +
    "func main(): Int {\n" +
    "  var xs: List[Int] = newList()\n" +
    "  xs.add(1)\n" +
    "  bump(xs[0])\n" +
    "  xs[0]\n" +
    "}\n"
  assertPanicsWith("index-expression inout argument", "must be a mutable l-value", { -> codegenOnly(src) })
}

test "an Int local passed to an inout Long parameter is a loud diagnostic, not a silent width mismatch (#6813)" {
  // The type checker's `argSatisfiesParam` widens arithmetic uniformly
  // across every parameter mode, so this type-checks; codegen must catch
  // the width mismatch itself rather than alias an i32 alloca through an
  // i64 by-ref pointer.
  val src = "package T\n" + "func bump(x: inout Long): Unit {\n" + "  x = x + 1\n" + "}\n" + "func main(): Int {\n" +
    "  var n = 5\n" +
    "  bump(n)\n" +
    "  0\n" +
    "}\n"
  assertPanicsWith(
    "Int local against an inout Long parameter",
    "must have the parameter's exact type",
    { -> codegenOnly(src) }
  )
}

test "an Int local passed to an out Long parameter is a loud diagnostic, not a silent width mismatch (#6813)" {
  // Same width-mismatch hazard as the `inout Long` case above, but for
  // `out` mode — `lowerByRefArg`'s panic guard applies identically to
  // both by-ref parameter modes since neither copies a widened value.
  val src = "package T\n" + "func setTo(x: out Long, v: in Long): Unit {\n" + "  x = v\n" + "}\n" +
    "func main(): Int {\n" +
    "  var n = 0\n" +
    "  setTo(n, 5)\n" +
    "  0\n" +
    "}\n"
  assertPanicsWith(
    "Int local against an out Long parameter",
    "must have the parameter's exact type",
    { -> codegenOnly(src) }
  )
}

test "a record field passed to a mismatched-type inout parameter is a loud diagnostic (#6813)" {
  val src = "package T\n" + "record Box {\n" + "  var n: Int\n" + "}\n" + "func bump(x: inout Long): Unit {\n" +
    "  x = x + 1\n" +
    "}\n" +
    "func main(): Int {\n" +
    "  val b = Box(n = 5)\n" +
    "  bump(b.n)\n" +
    "  0\n" +
    "}\n"
  assertPanicsWith(
    "Int field against an inout Long parameter",
    "must have the parameter's exact type",
    { -> codegenOnly(src) }
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// Interface methods with by-ref parameters, and a borrow aliasing the by-ref
// place of the same call (#8183).
// ─────────────────────────────────────────────────────────────────────────────
test "out/inout String and record parameters through an interface, heap and by-value implementers (ASan)" {
  val src = "package T\n" + "ref record Tag {\n  var s: String\n}\n" + "record Pt {\n  x: Int\n  y: Int\n}\n" +
    "ref record Heap {\n  var n: Int\n  name: String\n}\n" +
    "interface Sink {\n" +
    "  func fill(self: in Self, k: out Int, s: inout String, t: inout Tag): Int\n" +
    "}\n" +
    "impl Sink for Heap {\n" +
    "  func fill(self: in Self, k: out Int, s: inout String, t: inout Tag): Int {\n" +
    "    k = self.n\n" +
    "    s = s + self.name\n" +
    "    t = Tag(s = t.s + \"h\")\n" +
    "    self.n * 2\n" +
    "  }\n" +
    "}\n" +
    "impl Sink for Pt {\n" +
    "  func fill(self: in Self, k: out Int, s: inout String, t: inout Tag): Int {\n" +
    "    k = self.y\n" +
    "    s = s + \"p\"\n" +
    "    t.s = t.s + \"v\"\n" +
    "    self.x + self.y\n" +
    "  }\n" +
    "}\n" +
    "func via(z: in Sink, s: inout String, t: inout Tag): Int {\n" +
    "  var k = 0\n" +
    "  val r = z.fill(k, s, t)\n" +
    "  r * 100 + k\n" +
    "}\n" +
    "func main(): Int {\n" +
    "  var s = \"a\"\n" +
    "  var t = Tag(s = \"t\")\n" +
    "  var total = 0\n" +
    "  var i = 0\n" +
    "  while i < 50 {\n" +
    "    total = total + via(Heap(n = 1, name = \"q\" + \"r\"), s, t) + via(Pt(x = 2, y = 3), s, t)\n" +
    "    i = i + 1\n" +
    "  }\n" +
    "  if total == 50 * (201 + 503) and s.length == 1 + 50 * 3 and t.s.length == 1 + 50 * 2 {\n" +
    "    0\n" +
    "  } else {\n" +
    "    1\n" +
    "  }\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 0, "the interface call writes the caller's places, leak-free (ASan)")
}

func aliasSource(call: in String): String {
  "package T\n" + "record C {\n  tag: String\n}\n" + "interface Sink {\n" +
    "  func swapI(self: in Self, other: inout Sink): Int\n" +
    "}\n" +
    "impl Sink for C {\n" +
    "  func swapI(self: in Self, other: inout Sink): Int {\n" +
    "    other = C(tag = \"new\" + \"!\")\n" +
    "    self.tag.length\n" +
    "  }\n" +
    "}\n" +
    "func C.swapD(self: in C, other: inout C): Int {\n" +
    "  other = C(tag = \"new\" + \"!\")\n" +
    "  self.tag.length\n" +
    "}\n" +
    "func swapF(a: in C, other: inout C): Int {\n" +
    "  other = C(tag = \"new\" + \"!\")\n" +
    "  a.tag.length\n" +
    "}\n" +
    "func swapG[T](a: in T, other: inout T, fresh: in T): T {\n" +
    "  other = fresh\n" +
    "  a\n" +
    "}\n" +
    "func mk(): Sink {\n  C(tag = \"orig\" + \"!!\")\n}\n" +
    "func main(): Int {\n" +
    call +
    "}\n"
}

test "a borrow that is also the by-ref place of the same call stays alive (ASan)" {
  val plain = aliasSource(
    "  var k = C(tag = \"orig\" + \"!!\")\n  val n = swapF(k, k)\n  if n == 6 and k.tag == \"new!\" { 0 } else { 1 }\n"
  )
  assertEqualInt(compileAndRunAsan(plain).exitCode, 0, "swapF(k, k)")
  val dotted = aliasSource(
    "  var k = C(tag = \"orig\" + \"!!\")\n  val n = k.swapD(k)\n  if n == 6 and k.tag == \"new!\" { 0 } else { 1 }\n"
  )
  assertEqualInt(compileAndRunAsan(dotted).exitCode, 0, "k.swapD(k)")
  val viaIface = aliasSource("  var k: Sink = mk()\n  val n = k.swapI(k)\n  if n == 6 { 0 } else { 1 }\n")
  assertEqualInt(compileAndRunAsan(viaIface).exitCode, 0, "k.swapI(k) through the interface")
  val viaGeneric = aliasSource(
    "  var k = C(tag = \"orig\" + \"!!\")\n  val r = swapG(k, k, C(tag = \"new\" + \"!\"))\n  if r.tag == \"orig!!\" and k.tag == \"new!\" { 0 } else { 1 }\n"
  )
  assertEqualInt(compileAndRunAsan(viaGeneric).exitCode, 0, "swapG(k, k, ...)")
}

func selfIfaceSource(recordDecl: in String, ctor: in String, mainBody: in String): String {
  "package T\n" + "interface Sw {\n" + "  func swapWith(self: in Self, other: inout Self): Unit\n" +
    "  func mk(self: in Self, j: in Int, other: out Self): Unit\n" +
    "  func total(self: in Self): Int\n" +
    "}\n" +
    recordDecl +
    "impl Sw for " +
    ctor +
    " {\n" +
    "  func swapWith(self: in Self, other: inout Self): Unit {\n" +
    "    other = " +
    ctor +
    "(n = self.n + other.n)\n" +
    "  }\n" +
    "  func mk(self: in Self, j: in Int, other: out Self): Unit {\n" +
    "    other = " +
    ctor +
    "(n = self.n + j)\n" +
    "  }\n" +
    "  func total(self: in Self): Int {\n" +
    "    self.n\n" +
    "  }\n" +
    "}\n" +
    "func main(): Int {\n" +
    mainBody +
    "}\n"
}

test "a by-value Self parameter and a Self result through an interface value, by-value and heap implementers (ASan)" {
  val src = "package T\n" + "interface Dup {\n" + "  func dup(self: in Self): Self\n" +
    "  func combine(self: in Self, other: in Self): Int\n" +
    "  func weight(self: in Self): Int\n" +
    "}\n" +
    "record Box {\n  w: Int\n}\n" +
    "ref record Cell {\n  var w: Int\n}\n" +
    "impl Dup for Box {\n" +
    "  func dup(self: in Self): Self {\n    Box(w = self.w + 1)\n  }\n" +
    "  func combine(self: in Self, other: in Self): Int {\n    self.w + other.w\n  }\n" +
    "  func weight(self: in Self): Int {\n    self.w\n  }\n" +
    "}\n" +
    "impl Dup for Cell {\n" +
    "  func dup(self: in Self): Self {\n    Cell(w = self.w + 10)\n  }\n" +
    "  func combine(self: in Self, other: in Self): Int {\n    self.w * other.w\n  }\n" +
    "  func weight(self: in Self): Int {\n    self.w\n  }\n" +
    "}\n" +
    "func run(d: in Dup): Int {\n  val e = d.dup()\n  d.combine(e) + e.weight()\n}\n" +
    "func main(): Int {\n  run(Box(w = 3)) + run(Cell(w = 2))\n}\n"
  assertEqualInt(compileAndRunAsan(src).exitCode, 47, "11 for the by-value implementer, 36 for the heap one, leak-free")
}

test "an out/inout Self parameter through an interface value, by-value implementer (#8252)" {
  val decl = "record A {\n  n: Int\n}\n"
  val inoutCall = selfIfaceSource(
    decl,
    "A",
    "  val k: Sw = A(n = 1)\n  var o: Sw = A(n = 2)\n  k.swapWith(o)\n  if o.total() == 3 and k.total() == 1 { 0 } else { 1 }\n"
  )
  assertEqualInt(compileAndRunAsan(inoutCall).exitCode, 0, "inout Self through the interface")
  val shared = selfIfaceSource(
    decl,
    "A",
    "  val k: Sw = A(n = 1)\n  var o: Sw = A(n = 2)\n  val keep: Sw = o\n  k.swapWith(o)\n  k.swapWith(o)\n" +
      "  if o.total() == 4 and keep.total() == 2 { 0 } else { 1 }\n"
  )
  assertEqualInt(compileAndRunAsan(shared).exitCode, 0, "a copy of the interface value keeps the old value")
  val outNamed = selfIfaceSource(
    decl,
    "A",
    "  val k: Sw = A(n = 1)\n  var o: Sw = A(n = 2)\n  k.mk(other = o, j = 3)\n  if o.total() == 4 { 0 } else { 1 }\n"
  )
  assertEqualInt(compileAndRunAsan(outNamed).exitCode, 0, "out Self, named arguments")
  val recvIsPlace = selfIfaceSource(
    decl,
    "A",
    "  var k: Sw = A(n = 5)\n  k.swapWith(k)\n  if k.total() == 10 { 0 } else { 1 }\n"
  )
  assertEqualInt(compileAndRunAsan(recvIsPlace).exitCode, 0, "the receiver is also the place")
}

test "an out/inout Self parameter through an interface value, heap implementer (#8252)" {
  val decl = "ref record H {\n  var n: Int\n  var tag: String = \"a\" + \"b\"\n}\n"
  val inoutCall = selfIfaceSource(
    decl,
    "H",
    "  val k: Sw = H(n = 1)\n  var o: Sw = H(n = 2)\n  k.swapWith(o)\n  if o.total() == 3 and k.total() == 1 { 0 } else { 1 }\n"
  )
  assertEqualInt(compileAndRunAsan(inoutCall).exitCode, 0, "inout Self, heap implementer")
  val outNamed = selfIfaceSource(
    decl,
    "H",
    "  val k: Sw = H(n = 1)\n  var o: Sw = H(n = 2)\n  k.mk(other = o, j = 3)\n  if o.total() == 4 { 0 } else { 1 }\n"
  )
  assertEqualInt(compileAndRunAsan(outNamed).exitCode, 0, "out Self, heap implementer")
  val loop = selfIfaceSource(
    decl,
    "H",
    "  val k: Sw = H(n = 1)\n  var o: Sw = H(n = 0)\n  var i = 0\n  while i < 50 {\n    k.swapWith(o)\n    i = i + 1\n  }\n  if o.total() == 50 { 0 } else { 1 }\n"
  )
  assertEqualInt(compileAndRunAsan(loop).exitCode, 0, "repeated calls do not leak")
}

test "an out/inout Self parameter through an interface value, other argument shapes (#8252)" {
  val decl = "record A {\n  n: Int\n}\n"
  val wrongType = selfIfaceSource(decl, "A", "  val k: Sw = A(n = 1)\n  var o = A(n = 2)\n  k.swapWith(o)\n  0\n")
  assertPanicsWith("a place of the implementing type", "error[T0232]", { -> codegenOnly(wrongType) })
  val direct = selfIfaceSource(decl, "A", "  val k = A(n = 1)\n  var o = A(n = 2)\n  k.swapWith(o)\n  o.n\n")
  assertEqualInt(compileAndRunAsan(direct).exitCode, 3, "the same call on the implementing type")
}

test "a captured variable passed by reference inside a closure is written through (#10539)" {
  val src = "package T\n" + "func incr(x: inout Int): Unit {\n" + "  x = x + 1\n" + "}\n" + "func main(): Int {\n" +
    "  var k = 1\n" +
    "  val f: () -> Unit = { -> incr(k) }\n" +
    "  f()\n" +
    "  f()\n" +
    "  k\n" +
    "}\n"
  assertEqualInt(compileAndRunAsan(src).exitCode, 3, "captured Int")
  val rec = "package T\n" + "record C {\n  t: String\n}\n" + "func reset(x: inout C): Unit {\n" +
    "  x = C(t = \"new\" + \"!\")\n" +
    "}\n" +
    "func main(): Int {\n" +
    "  var k = C(t = \"orig\" + \"!\")\n" +
    "  val f: () -> Unit = { -> reset(k) }\n" +
    "  f()\n" +
    "  if k.t == \"new!\" { 0 } else { 1 }\n" +
    "}\n"
  assertEqualInt(compileAndRunAsan(rec).exitCode, 0, "captured record")
  val fine = "package T\n" + "ref record H {\n  var n: Int\n}\n" + "func incr(x: inout Int): Unit {\n" + "  x = x + 1\n" +
    "}\n" +
    "func main(): Int {\n" +
    "  val h = H(n = 1)\n" +
    "  val f: () -> Int = { -> var j = 10; incr(j); incr(h.n); j }\n" +
    "  val r = f()\n" +
    "  r + h.n\n" +
    "}\n"
  assertEqualInt(compileAndRunAsan(fine).exitCode, 13, "a closure-local variable and a captured record's field")
}

// ─────────────────────────────────────────────────────────────────────────────
// `out`/`inout` parameters of protected-type members (#8184): the lock
// wrapper forwards the place's pointer to the inner body.
// ─────────────────────────────────────────────────────────────────────────────
// This harness runs codegen without the middle end, so the source is written
// in the shape the contract elaborator gives an `impl` for a protected type:
// its methods moved into the type as entries (the explicit `self` included)
// and the impl left empty (#7457).  `protected_byref_self_test.l` runs the
// written-out form on every target.
test "out/inout heap arguments to protected entries, funcs and interface impls (ASan)" {
  val src = "package T\n" + "ref record Tag {\n  var s: String\n}\n" + "interface Sink {\n" +
    "  func fill(self: in Self, k: out Int, s: inout String, t: inout Tag): Int\n" +
    "}\n" +
    "protected type Box {\n" +
    "  var name: String = \"b\"\n" +
    "  var n: Int = 0\n" +
    "  entry swap(s: inout String, t: out Tag): Unit {\n" +
    "    val prev = name\n" +
    "    name = s + \"!\"\n" +
    "    s = prev\n" +
    "    t = Tag(s = name + \"t\")\n" +
    "  }\n" +
    "  func peek(s: out String, t: inout Tag): Int {\n" +
    "    s = name + \"?\"\n" +
    "    t.s = t.s + \"p\"\n" +
    "    n\n" +
    "  }\n" +
    "  entry replace(other: inout Box): Unit {\n" +
    "    other = Box(name = \"fresh\" + \"!\")\n" +
    "    n = n + 1\n" +
    "  }\n" +
    "}\n" +
    "impl Sink for Box {\n" +
    "  func fill(self: in Self, k: out Int, s: inout String, t: inout Tag): Int {\n" +
    "    n = n + 1\n" +
    "    k = n\n" +
    "    s = s + \"f\"\n" +
    "    t = Tag(s = t.s + \"h\")\n" +
    "    n * 2\n" +
    "  }\n" +
    "}\n" +
    "func via(z: in Sink, s: inout String, t: inout Tag): Int {\n" +
    "  var k = 0\n" +
    "  val r = z.fill(k, s, t)\n" +
    "  r + k\n" +
    "}\n" +
    "func main(): Int {\n" +
    "  val b = Box()\n" +
    "  var s = \"x\" + \"y\"\n" +
    "  var t = Tag(s = \"t\")\n" +
    "  var sum = 0\n" +
    "  var i = 0\n" +
    "  while i < 50 {\n" +
    "    b.swap(s, t)\n" +
    "    var p = \"\"\n" +
    "    sum = sum + b.peek(p, t) + p.length\n" +
    "    sum = sum + via(b, s, t)\n" +
    "    i = i + 1\n" +
    "  }\n" +
    "  var c = Box(name = \"self\" + \"!\")\n" +
    "  c.replace(c)\n" +
    "  var q = \"\"\n" +
    "  var u = Tag(s = \"\")\n" +
    "  c.peek(q, u)\n" +
    "  if sum > 0 and s.length > 0 and t.s.length > 0 and q == \"fresh!?\" { 0 } else { 1 }\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 0, "each member writes the caller's places, leak-free (ASan)")
}
