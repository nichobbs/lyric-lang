//! delegate_adapt.l - a function value that is not a lambda literal, passed for a parameter the host types as a delegate (docs/70 phase 4c, D1474):
//! it is re-wrapped as `{ p -> f(p) }` built as the host's delegate (`ThreadStart` named, `Action<int>` closed over a value type, `MatchEvaluator`
//! named with a reference parameter and result, `Action<int>` for `Parallel.For` with a value-type parameter, `Predicate<int>` over a closed `List<int>` with a value-type result, D1477), so the host calls a delegate of its own type rather than the erased `Action`/`Func` of docs/52.
package DelegateAdaptViaTir

import Std.Core
import Std.Console as Console

extern type Thread = "System.Threading.Thread"

@externTarget("System.Threading.Thread..ctor")
func newThread(work: in () -> Unit): Thread = ()

@externInstance
@externTarget("System.Threading.Thread.Start")
func startThread(t: in Thread): Unit = ()

@externInstance
@externTarget("System.Threading.Thread.Join")
func joinThread(t: in Thread): Unit = ()

extern type NetMatch = "System.Text.RegularExpressions.Match"

@externInstance
@externTarget("System.Text.RegularExpressions.Capture.get_Value")
func matchValue(m: in NetMatch): String = ()

@externTarget("System.Text.RegularExpressions.Regex.Replace")
func regexReplace(input: in String, pattern: in String, evaluator: in (NetMatch) -> String): String = ()

extern type LoopResult = "System.Threading.Tasks.ParallelLoopResult"

@externTarget("System.Threading.Tasks.Parallel.For")
func parallelFor(from: in Int, to: in Int, body: in (Int) -> Unit): LoopResult = ()

extern type IntList = "System.Collections.Generic.List`1[System.Int32]"

@externTarget("System.Collections.Generic.List`1[System.Int32]..ctor")
func newIntList(): IntList = ()

@externTarget("System.Collections.Generic.List`1[System.Int32].Add")
func intListAdd(l: in IntList, x: in Int): Unit = ()

@externTarget("System.Collections.Generic.List`1[System.Int32].FindIndex")
func intListFindIndex(l: in IntList, p: in (Int) -> Bool): Int = ()

func big(x: in Int): Bool = x > 3

func wrap(m: in NetMatch): String = "<" + matchValue(m) + ">"

func makeWorker(label: in String): () -> Unit {
  { -> Console.println("worker " + label) }
}

func main(): Int {
  val w = makeWorker("one")
  val t = newThread(w)
  startThread(t)
  joinThread(t)
  val ev = { m: NetMatch -> "[" + matchValue(m) + "]" }
  Console.println(regexReplace("a1b22", "[0-9]+", ev))
  Console.println(regexReplace("x7", "[0-9]+", wrap))
  val body = { i: Int -> Console.println("iteration " + toString(i)) }
  val done = parallelFor(5, 6, body)
  val l = newIntList()
  intListAdd(l, 3)
  intListAdd(l, 4)
  intListAdd(l, 9)
  Console.println(intListFindIndex(l, big))
  Console.println(intListFindIndex(l, { x: Int -> x > 100 }))
  0
}
