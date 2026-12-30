//! llvm_self_test_self_iface.l — end-to-end self-test for `Self` in an
//! interface method signature on `--target native` (#7585).
//!
//! Before this feature, ANY interface whose method mentions `Self` (as a
//! parameter, a return, or the implicit receiver's own type) failed to
//! compile: `registerInterfaceTypes` resolves every interface method's
//! declared param/return types through the AST type lowering, whose fallback
//! arm panicked ("this type form is not yet supported for --target
//! native") on a bare `TSelf` — a hard compile-time failure at interface
//! registration, before any record- or protected-type-specific lowering
//! ever ran. This affected record impls (pre-existing) and protected-type
//! impls (newly reachable once D-progress-1013/#7550 lifted the shared
//! type checker's T0136 rejection for `Self` on protected impls).
//!
//! Fix (D-progress-1016): a bare `Self` erases to a pointer-width `i8*` in the
//! interface's own vtable slot signature — matching the interface box's
//! own erased `obj` slot, ABI-compatible with every concrete impl's
//! pointer-width receiver via the SAME unchecked function-pointer bitcast
//! `ifaceVtableInitStr` already performs for every vtable slot. A
//! `Self`-typed argument dispatched through an interface receiver (its
//! checker-assigned static type is the interface itself, T0113) is
//! unboxed to its raw object pointer at the call site (`coerceTo`); a
//! `Self`-returning call dispatched through an interface receiver reboxes
//! the erased result into a FRESH interface value reusing the receiver's
//! own already-loaded vtable pointer (`lowerIfaceDispatch`). A record or
//! protected impl method's OWN signature is substituted to the concrete
//! type before it ever reaches codegen (`substSelfInFn`/
//! `collectImplMethods`/`registerProtectedMember`), so calling on the
//! CONCRETE receiver needs no narrowing bookkeeping at all.
//!
//! `Self` NESTED inside a generic type argument (`List[Self]`,
//! `Option[Self]`) is rejected for every target by the type checker (T0236,
//! D1488; `typechecker_self_test.l` covers it), so it never reaches native.
//!
//! Note: calling an ordinary (non-`Self`) `impl` method directly on a
//! CONCRETE record receiver (`sq.area()` where `sq: Square`, not
//! interface-typed) was a separate, pre-existing native gap unrelated to
//! this feature — impl methods on a record were only reachable through an
//! interface-typed receiver on `--target native` (`collectImplMethods`
//! registers them under the collision-free `<Record>.<Iface>.<method>` IR
//! name, which ordinary UFCS resolution never looked up). Fixed in #7600
//! (`registerImplDirectMethods`, `llvm_self_test_impl_direct.l`).
//! Protected-type members were unaffected by that gap
//! (`registerProtectedMember` always registers under the bare
//! `<pkg>.<method>` name), so this file's concrete-receiver cases still use
//! a protected type; every record case here is exercised via an
//! interface-typed receiver, matching every other record/interface test in
//! `llvm_self_test_n3.l`.
//!
//! Requires `clang` on PATH and a built runtime (`make -C lyric-rt`).
//! Run via native `lyric test` with LYRIC_LOAD_COMPILER=1:
//!   make -C lyric-rt && LYRIC_LOAD_COMPILER=1 lyric test lyric-compiler/lyric/llvm_self_test_self_iface.l
@test_module
package Lyric.LlvmSelfTestSelfIface

import Std.Core
import Std.Collections
import Std.Errors
import Std.Testing
import Std.File as File
import Std.Path as Path
import Std.Process as Process
import Std.Environment as Environment
import Std.String as Str
import Std.Uuid as Uuid
import Lyric.Parser
import Lyric.LlvmCodegen
import Lyric.Emitter as Emitter
import Lyric.LlvmBridge

// ─────────────────────────────────────────────────────────────────────────────
// Harness (mirrors llvm_heap_self_test.l's ASan-capable variant).
// ─────────────────────────────────────────────────────────────────────────────
record RunOutcome {
  exitCode: Int
  stdout: String
}

func compileAndRunWith(source: in String, sanitize: in Bool): RunOutcome {
  val stdlib = Emitter.findStdlibSourcesNative()
  val dir = nativeScratchDir("lyric-llvm-self-iface-selftest")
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

/// ASan+LSan build: leaks, use-after-free, and double-free all exit
/// non-zero, so `exitCode == 0` verifies the emitted ARC protocol for the
/// erased `Self` slot, the interface-box unboxing extraction, and the
/// rebox-on-return path.
func compileAndRunAsan(source: in String): RunOutcome {
  compileAndRunWith(source, true)
}

// ─────────────────────────────────────────────────────────────────────────────
// Record impl: `Self` parameter and `Self` return, dispatched through an
// interface-typed receiver (records are only reachable this way on native
// today — see the file header note).
// ─────────────────────────────────────────────────────────────────────────────
val mergeableRecordSrc: String = "package T\n" + "interface Mergeable {\n" + "  func merge(other: in Self): Int\n" + "  func fresh(): Self\n" + "  func value(): Int\n" + "}\n" + "record R {\n" + "  x: Int\n" + "}\n" + "impl Mergeable for R {\n" + "  func merge(other: in Self): Int {\n" + "    self.x + other.x\n" + "  }\n" + "  func fresh(): Self {\n" + "    R(x = self.x + 1)\n" + "  }\n" + "  func value(): Int {\n" + "    self.x\n" + "  }\n" + "}\n"

test "record: a Self parameter through an interface receiver reads the other instance's own field" {
  val src = mergeableRecordSrc + "func callMerge(m: in Mergeable, other: in Mergeable): Int {\n" + "  m.merge(other)\n" +
    "}\n" +
    "func main(): Int {\n" +
    "  val r: Mergeable = R(x = 5)\n" +
    "  val r2: Mergeable = R(x = 7)\n" +
    "  callMerge(r, r2)\n" +
    "}\n"
  val r = compileAndRun(src)
  assertEqualInt(r.exitCode, 12, "5 + 7 through Mergeable.merge, other unboxed from the interface")
}

test "record: a Self return through an interface receiver types as the interface, and chains" {
  val src = mergeableRecordSrc + "func viaIface(m: in Mergeable): Int {\n" + "  val f = m.fresh()\n" +
    "  val g = f.fresh()\n" +
    "  g.value()\n" +
    "}\n" +
    "func main(): Int {\n" +
    "  val r: Mergeable = R(x = 5)\n" +
    "  viaIface(r)\n" +
    "}\n"
  val r = compileAndRun(src)
  assertEqualInt(r.exitCode, 7, "5 + 1 + 1: fresh() rebox lets the untyped local chain a second interface call")
}

test "record: Self through the interface is ASan-clean (retain/release balanced across box and rebox)" {
  val src = mergeableRecordSrc + "func viaIface(m: in Mergeable, other: in Mergeable): Int {\n" +
    "  val n = m.merge(other)\n" +
    "  val f = m.fresh()\n" +
    "  n + f.value()\n" +
    "}\n" +
    "func main(): Int {\n" +
    "  var i = 0\n" +
    "  var total = 0\n" +
    "  while i < 50 {\n" +
    "    val r: Mergeable = R(x = i)\n" +
    "    val r2: Mergeable = R(x = i + 1)\n" +
    "    total = total + viaIface(r, r2)\n" +
    "    i = i + 1\n" +
    "  }\n" +
    "  if total == total { 0 } else { 1 }\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 0, "no leak / use-after-free / double-free through the interface-box + rebox path")
}

test "record: a not-yet-boxed CONCRETE argument at a Self-through-interface parameter upcasts, not just an already-boxed one" {
  val src = mergeableRecordSrc + "func main(): Int {\n" + "  val r: Mergeable = R(x = 5)\n" + "  val r2 = R(x = 7)\n" +
    "  r.merge(r2)\n" +
    "}\n"
  val r = compileAndRun(src)
  assertEqualInt(
    r.exitCode,
    12,
    "r2's static type is the concrete record R (never boxed), not Mergeable — coerceTo must bitcast it to the erased i8* slot directly instead of only handling an already-boxed interface value"
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// Protected type impl: `Self` parameter and `Self` return, both via the
// CONCRETE receiver (protected members are registered under a bare name,
// reachable via ordinary UFCS — see D-progress-1013) and via an
// interface-typed receiver.
// ─────────────────────────────────────────────────────────────────────────────
val mergerProtectedSrc: String = "package T\n" + "interface Merger {\n" + "  func merge(other: in Self): Int\n" + "  func fresh(): Self\n" + "  func value(): Int\n" + "}\n" + "protected type Acc {\n" + "  var n: Int = 0\n" + "}\n" + "impl Merger for Acc {\n" + "  func merge(other: in Self): Int {\n" + "    n = n + other.value()\n" + "    n\n" + "  }\n" + "  func fresh(): Self {\n" + "    Acc(n = n)\n" + "  }\n" + "  func value(): Int {\n" + "    self.n\n" + "  }\n" + "}\n"

test "protected: a Self parameter and Self return via the CONCRETE receiver" {
  val src = mergerProtectedSrc + "func main(): Int {\n" + "  val a = Acc(n = 10)\n" + "  val b = Acc(n = 5)\n" +
    "  val sum = a.merge(b)\n" +
    "  val f = a.fresh()\n" +
    "  sum + f.value()\n" +
    "}\n"
  val r = compileAndRun(src)
  assertEqualInt(r.exitCode, 30, "(10+5) + 15: merge mutates a.n, fresh() snapshots it concretely")
}

test "protected: a Self parameter and Self return via an interface receiver" {
  val src = mergerProtectedSrc + "func viaIface(m: in Merger, other: in Merger): Int {\n" +
    "  val sum = m.merge(other)\n" +
    "  val f = m.fresh()\n" +
    "  sum + f.value()\n" +
    "}\n" +
    "func main(): Int {\n" +
    "  val a: Merger = Acc(n = 3)\n" +
    "  val b: Merger = Acc(n = 4)\n" +
    "  viaIface(a, b)\n" +
    "}\n"
  val r = compileAndRun(src)
  assertEqualInt(r.exitCode, 14, "(3+4) + 7: same result dispatched through the interface")
}

test "protected: Self through the interface is ASan-clean" {
  val src = mergerProtectedSrc + "func viaIface(m: in Merger, other: in Merger): Int {\n" +
    "  val sum = m.merge(other)\n" +
    "  val f = m.fresh()\n" +
    "  sum + f.value()\n" +
    "}\n" +
    "func main(): Int {\n" +
    "  var i = 0\n" +
    "  var total = 0\n" +
    "  while i < 50 {\n" +
    "    val a: Merger = Acc(n = i)\n" +
    "    val b: Merger = Acc(n = i + 1)\n" +
    "    total = total + viaIface(a, b)\n" +
    "    i = i + 1\n" +
    "  }\n" +
    "  if total == total { 0 } else { 1 }\n" +
    "}\n"
  val r = compileAndRunAsan(src)
  assertEqualInt(r.exitCode, 0, "no leak / use-after-free / double-free for the protected-impl interface path")
}
