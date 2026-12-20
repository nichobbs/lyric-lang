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

extern type NetTask = "System.Threading.Tasks.Task"

extern type NetMatch = "System.Text.RegularExpressions.Match"

@externTarget("System.Threading.Tasks.Task.FromResult")
func completedTask(n: in Int): NetTask = ()

@externTarget("System.Threading.Tasks.Task.Run")
func runTask(work: in () -> NetTask): NetTask = ()

@externInstance
@externTarget("System.Threading.Tasks.Task.Wait")
func waitTask(t: in NetTask): Unit = ()

@externInstance
@externTarget("System.Text.RegularExpressions.Capture.get_Value")
func matchValue(m: in NetMatch): String = ()

@externTarget("System.Text.RegularExpressions.Regex.Replace")
func regexReplace(input: in String, pattern: in String, evaluator: in (NetMatch) -> String): String = ()

func main(): Int {
  val ran = runTask({ -> completedTask(7) })
  waitTask(ran)
  println("task done")
  println(regexReplace("a1b22", "[0-9]+", { m: NetMatch -> "<" + matchValue(m) + ">" }))
  val t = newThread({ -> println("worker ran") })
  startThread(t)
  joinThread(t)
  println("joined")
  return 0
}
