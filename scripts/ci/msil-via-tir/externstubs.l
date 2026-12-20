//! externstubs.l - `@externTarget` functions emitted from their TIR types on dotnet (docs/70 phase 4c part 9, D1163): the stub
//! is the call of the host member its `externTarget` and `externHint` name, with the parameter and result types the TIR gives
//! the function, and counts as lowered.  Static, instance and constructor targets, a `Unit` result and an overloaded member
//! lower from TIR; `msil-via-tir-e2e.sh` runs it both ways.
package ExternStubsViaTirMsil

import Std.Core

extern type Queue = "System.Collections.Queue"

@externTarget("System.Math.Max")
func maxOf(a: in Int, b: in Int): Int = ()

@externTarget("System.Math.Pow")
func power(a: in Double, b: in Double): Double = ()

@externTarget("System.String.Concat")
func concat2(a: in String, b: in String): String = ()

@externTarget("System.String.IsNullOrEmpty")
func isEmpty(s: in String): Bool = ()

@externTarget("System.Collections.Queue..ctor")
func newQueue(): Queue = ()

@externInstance
@externTarget("System.Collections.Queue.Enqueue")
func enqueue(q: in Queue, item: in String): Unit = ()

@externInstance
@externTarget("System.Collections.Queue.get_Count")
func queueCount(q: in Queue): Int = ()

func main(): Int {
  println(maxOf(3, 9))
  println(power(2.0, 10.0))
  println(concat2("ab", "cd"))
  println(isEmpty(""))
  println(isEmpty("x"))
  val q = newQueue()
  enqueue(q, "a")
  enqueue(q, "b")
  println(queueCount(q))
  return 0
}
