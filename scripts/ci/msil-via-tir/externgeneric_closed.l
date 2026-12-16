//! externgeneric_closed.l - an `@externTarget` constructor, member and property of a CLOSED generic host type (`List`1[System.Int32]`) lower from
//! TIR (docs/70 phase 4c part 26, D1476, #10131).  The arity of the declaring type was read from the digits of its type arguments (`Int32` made it 132), so the
//! wrappers took the generic-declaring path with the wrong arity and the PE failed to load with a BadImageFormatException.
package ExternGenericClosedCtorViaTirMsil

import Std.Core

extern type IntList = "System.Collections.Generic.List`1[System.Int32]"

@externTarget("System.Collections.Generic.List`1[System.Int32]..ctor")
func newIntList(): IntList = ()

@externTarget("System.Collections.Generic.List`1[System.Int32].Add")
func intListAdd(l: in IntList, x: in Int): Unit = ()

@externTarget("System.Collections.Generic.List`1[System.Int32].get_Count")
func intListCount(l: in IntList): Int = ()

func main(): Int {
  val l = newIntList()
  intListAdd(l, 3)
  intListAdd(l, 4)
  println(intListCount(l))
  return 0
}
