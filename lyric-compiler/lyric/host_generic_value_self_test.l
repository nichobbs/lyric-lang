//! host_generic_value_self_test.l: host generic value types in the typed-IR lowering of the MSIL backend (docs/70 phase 4c, D1465).
//!
//! A host generic struct (`ValueTuple<int, int>`, `ValueTask<int>`) is a local, a parameter and a result of its own closed
//! `GENERICINST VALUETYPE`, its value-type-ness read from the host's metadata, not `object`.  A generic static host method
//! (`Array.IndexOf<T>`, `ValueTask.FromResult<T>`) is a call through a `MethodSpec`.  An `@externTarget` instance member of a generic
//! struct (`ValueTask<T>.Result`) is called on the address of its receiver with `call`, whether the receiver arrives as the struct or
//! boxed (docs/50).  Run with `LYRIC_MSIL_TIR_STRICT=1` so that a function the typed-IR lowering refuses fails the build.
@test_module
package Lyric.HostGenericValueSelfTest

import Std.Core
import Std.Testing

extern type ValueTupleT = "System.ValueTuple"

extern type ValueTaskT = "System.Threading.Tasks.ValueTask"

extern type Vt[T] = "System.Threading.Tasks.ValueTask`1"

extern type VtInt = "System.Threading.Tasks.ValueTask`1[System.Int32]"

extern type VtStr = "System.Threading.Tasks.ValueTask`1[System.String]"

@externTarget("System.Threading.Tasks.ValueTask`1..ctor")
func newVtInt(value: in Int): VtInt = ()

@externTarget("System.Threading.Tasks.ValueTask`1.get_Result")
func vtIntResult(vt: in VtInt): Int = ()

@externTarget("System.Threading.Tasks.ValueTask`1.get_IsCompleted")
func vtIntCompleted(vt: in VtInt): Bool = ()

@externTarget("System.Threading.Tasks.ValueTask`1..ctor")
func newVtStr(value: in String): VtStr = ()

@externTarget("System.Threading.Tasks.ValueTask`1.get_Result")
func vtStrResult(vt: in VtStr): String = ()

func completed(n: in Int): Vt[Int] = ValueTaskT.FromResult(n)

func passThrough(v: in Vt[Int]): Vt[Int] = v

test "a ValueTuple local is its closed struct and renders as the host renders it" {
  val p = ValueTupleT.Create(3, 4)
  assertEqual(toString(p), "(3, 4)", "ToString of ValueTuple<int, int>")
  val q = ValueTupleT.Create("a", 7, true)
  assertEqual(toString(q), "(a, 7, True)", "ToString of ValueTuple<string, int, bool>")
}

test "a ValueTask<int> is a local, a parameter and a result of its closed struct" {
  val v = passThrough(completed(42))
  assertEqual(toString(v), "42", "ToString of a ValueTask<int> built by FromResult")
}

test "an @externTarget instance member of a closed generic struct is called on the receiver's address" {
  val vt = newVtInt(7)
  assertEqualInt(vtIntResult(vt), 7, "ValueTask<int>.Result of a constructed value")
  assertTrue(vtIntCompleted(vt), "ValueTask<int>.IsCompleted")
  val ws = newVtStr("seven")
  assertEqual(vtStrResult(ws), "seven", "ValueTask<string>.Result")
}
