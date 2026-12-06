//! externdelegates.l - `@externTarget` functions with a function-typed parameter, emitted from their TIR types on dotnet (docs/70
//! phase 4c part 9, D1163): the parameter is the delegate type the host member's metadata names (`ThreadStart` for
//! `Thread(ThreadStart)`), and the lambda passed is built over it.  `msil-via-tir-e2e.sh` runs it both ways.
package ExternDelegatesViaTirMsil

import Std.Core

extern type Thread = "System.Threading.Thread"

@externTarget("System.Threading.Thread..ctor")
func newThread(work: in () -> Unit): Thread = ()

@externInstance
@externTarget("System.Threading.Thread.Start")
func startThread(t: in Thread): Unit = ()

@externInstance
@externTarget("System.Threading.Thread.Join")
func joinThread(t: in Thread): Unit = ()

func main(): Int {
  val t = newThread({ -> println("worker ran") })
  startThread(t)
  joinThread(t)
  println("joined")
  return 0
}
