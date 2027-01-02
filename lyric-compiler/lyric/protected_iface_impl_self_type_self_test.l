//! `Self` in an impl method signature on a protected type (#7550).
//!
//! `impl Iface for P` moves each impl method into `P` as a locked entry
//! (`protected_iface_impl_self_test.l`, #7457).  When the interface method's
//! signature mentions `Self` — as a bare parameter or return — the moved
//! entry keeps `Self` UNSUBSTITUTED, so MSIL and JVM erase it to
//! `object`/`Object` exactly as they erase the interface slot; no descriptor
//! mismatch arises.
//!
//! Runs on dotnet, the JVM, AND `--target native` (#7585): native erases a
//! bare `Self` in the interface's own vtable slot to a pointer-width `i8*`
//! (D-progress-1016), and substitutes `Self` to the concrete protected type in the
//! moved entry's own signature (`registerProtectedMember`) before it ever
//! reaches `typeToN`, mirroring the record-impl substitution
//! (`substSelfInFn`/`collectImplMethods`) that already worked pre-#7585.
//! `Lyric.LlvmCodegen.llvm_self_test_self_iface.l` covers the same shapes
//! directly against the native backend (including an ASan-clean ARC check);
//! this file's own native run is the end-to-end proof through the full
//! `Lyric.Pipeline` (contract elaborator + weaver) that
//! `llvm_self_test_self_iface.l`'s narrower harness bypasses.
//!
//! `Self` NESTED inside a generic type argument (`List[Self]`) is rejected for every target by the type checker (T0236, D1488; the
//! `reject/self_nested_in_type_argument` case), so this file keeps only the bare-`Self` cases.
@test_module
package ProtectedIfaceImplSelfTypeSelfTest

import Std.Core
import Std.Collections
import Std.Testing

pub interface Merger {
  func merge(other: in Self): Int
  func fresh(): Self
  func value(): Int
}

protected type Acc {
  var n: Int = 0
}

impl Merger for Acc {
  func merge(other: in Self): Int {
    n = n + other.n
    n
  }
  func fresh(): Self {
    Acc(n = n)
  }
  func value(): Int {
    self.n
  }
}

test "a Self parameter reads the other instance's own field, via an interface binding" {
  val a = Acc(n = 3)
  val b = Acc(n = 4)
  val m: Merger = a
  assertTrue(m.merge(b) == 7, "merge through the interface reads other's n")
}

test "a Self parameter reads the other instance's own field, via the concrete receiver" {
  val a = Acc(n = 10)
  val b = Acc(n = 5)
  assertTrue(a.merge(b) == 15, "merge via the concrete receiver")
}

test "a Self return narrows so the returned value's own members resolve, via an interface binding" {
  val a = Acc(n = 9)
  val m: Merger = a
  // Untyped local (#7586): a `Self`-returning call through an
  // INTERFACE-typed receiver types as the interface itself (T0113), and
  // `narrowSelfCallResult` now narrows the codegen-internal tracked type
  // (and checkcasts) to the interface class on JVM too, so an unannotated
  // `val` resolves a later method call through the interface rather than
  // falling to the erased Object auto-FFI guess.
  val f = m.fresh()
  assertTrue(f.value() == 9, "fresh() through the interface returns a usable Acc")
}

test "a Self return narrows so the returned value's own members resolve, via the concrete receiver" {
  val a = Acc(n = 21)
  val f = a.fresh()
  assertTrue(f.value() == 21, "fresh() via the concrete receiver returns a usable Acc")
}

// A protected member's own `Self` is the protected type in its body (#10685).
protected type Total {
  var n: Int = 0
  entry set(v: in Int): Unit {
    n = v
  }
  func sum(other: in Self): Int {
    n + other.n
  }
  entry absorb(other: in Self): Unit {
    n = n + other.n
  }
  func same(): Self {
    self
  }
}

test "a protected member reads the fields of a Self parameter and returns itself" {
  val a = Total()
  a.set(1)
  val b = Total()
  b.set(2)
  assertTrue(a.sum(b) == 3, "sum reads the other instance's field")
  a.absorb(b)
  assertTrue(a.same().sum(b) == 5, "absorb changed this instance, and same() returns it")
}
