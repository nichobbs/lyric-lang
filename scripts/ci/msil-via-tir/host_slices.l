package HostSlicesFixture

import Std.Collections

extern type NetAssembly = "System.Reflection.Assembly"
extern type NetDomain = "System.AppDomain"
extern type NetTask = "System.Threading.Tasks.Task"

@externTarget("System.Threading.Tasks.Task.WaitAny")
func waitAny(tasks: in slice[NetTask]): Int = ()

@externTarget("System.Threading.Tasks.Task.FromResult")
func completedTask(n: in Int): NetTask = ()

@externTarget("System.Threading.Tasks.Task.WaitAll")
func waitAll(tasks: in slice[NetTask]): Unit = ()

@externTarget("System.AppDomain.get_CurrentDomain")
func currentDomain(): NetDomain = ()

@externInstance
@externTarget("System.AppDomain.GetAssemblies")
func loadedAssemblies(d: in NetDomain): slice[NetAssembly] = ()

func countOf(xs: in slice[NetTask]): Int {
  xs.length
}

func main(): Int {
  val none: slice[NetTask] = []
  println(toString(countOf(none)))
  val asms = loadedAssemblies(currentDomain())
  var seen = 0
  for a in asms {
    seen = seen + 1
  }
  println(toString(seen == asms.length and seen > 0))
  val ts: List[NetTask] = newList()
  ts.add(completedTask(1))
  ts.add(completedTask(2))
  val arr: slice[NetTask] = ts.toArray()
  println(toString(arr.length))
  waitAll(arr)
  println(toString(waitAny(arr)))
  var n = 0
  for t in arr {
    n = n + 1
  }
  println(toString(n))
  0
}
