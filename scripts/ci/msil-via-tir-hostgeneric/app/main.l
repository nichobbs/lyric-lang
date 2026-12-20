//! A member of a closed generic host type read from source (docs/70 phase 4c, D1478, #10114): a public field of a generic struct
//! (`ValueTuple<int, int>.Item1`), a method (`Equals`), a property of a struct (`KeyValuePair<int, string>.Key`) and a property of a struct named
//! by a bracketed `extern type` (`ValueTask<int>.Result`) are called through a MemberRef on the receiver's closed type.  Built strict, so a
//! function the typed-IR lowering refuses fails the build (the AST lowering reports T0121 for each of these members).
package HGApp

import Std.Core
import Std.Console

extern type ValueTupleT = "System.ValueTuple"

extern type VtTwo[A, B] = "System.ValueTuple`2"

extern type KvT = "System.Collections.Generic.KeyValuePair"

extern type Kv[K, V] = "System.Collections.Generic.KeyValuePair`2"

extern type VtInt = "System.Threading.Tasks.ValueTask`1[System.Int32]"

@externTarget("System.Threading.Tasks.ValueTask`1..ctor")
func newVtInt(value: in Int): VtInt = ()

func pairOf(a: in Int, b: in Int): VtTwo[Int, Int] = ValueTupleT.Create(a, b)

func main(): Int {
  val p = pairOf(3, 4)
  println(toString(p.Item1))
  println(toString(p.Item2))
  println(toString(p.Equals(pairOf(3, 4))))
  val kv: Kv[Int, String] = KvT.Create(7, "seven")
  println(toString(kv.Key))
  println(kv.Value)
  val vt = newVtInt(9)
  println(toString(vt.Result))
  return 0
}
