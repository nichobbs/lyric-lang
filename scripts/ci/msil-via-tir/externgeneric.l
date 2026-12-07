//! externgeneric.l - instances of generic `@externTarget` functions over a closed generic host class, emitted from their TIR types
//! on dotnet (docs/70 phase 4c part 9, D1166): `ConcurrentDictionary<K, V>` is `object` in a signature (its type arguments erased,
//! as the AST lowering has it) and the member call is made through the closed instantiation; `Monitor.Enter`/`Exit` over a
//! generic `T`; an `out` parameter.  `msil-via-tir-e2e.sh` runs it both ways.
package ExternGenericViaTirMsil

import Std.Core

extern type ConcurrentDict[K, V] = "System.Collections.Concurrent.ConcurrentDictionary`2"

extern type ConcurrentQ[T] = "System.Collections.Concurrent.ConcurrentQueue`1"

ref record Gate {
  var hits: Int
}

@externTarget("System.Collections.Concurrent.ConcurrentDictionary`2..ctor")
func newDict[K, V](): ConcurrentDict[K, V] = ()

@externTarget("System.Collections.Concurrent.ConcurrentDictionary`2.TryAdd")
func dictTryAdd[K, V](dict: in ConcurrentDict[K, V], key: in K, value: in V): Bool = ()

@externTarget("System.Collections.Concurrent.ConcurrentDictionary`2.TryGetValue")
func dictTryGetValue[K, V](dict: in ConcurrentDict[K, V], key: in K, value: out V): Bool = ()

@externTarget("System.Collections.Concurrent.ConcurrentQueue`1..ctor")
func newQueueOf[T](): ConcurrentQ[T] = ()

@externInstance
@externTarget("System.Collections.Concurrent.ConcurrentQueue`1.Enqueue")
func queueEnqueue[T](q: in ConcurrentQ[T], item: in T): Unit = ()

@externInstance
@externTarget("System.Collections.Concurrent.ConcurrentQueue`1.get_Count")
func queueSize[T](q: in ConcurrentQ[T]): Int = ()

@axiom("System.Threading.Monitor.Enter acquires an exclusive lock on obj")
@externStatic
@externTarget("System.Threading.Monitor.Enter")
func monitorEnter[T](obj: in T): Unit = ()

@axiom("System.Threading.Monitor.Exit releases an exclusive lock on obj")
@externStatic
@externTarget("System.Threading.Monitor.Exit")
func monitorExit[T](obj: in T): Unit = ()

func remember(d: in ConcurrentDict[String, String], k: in String, v: in String): Bool {
  dictTryAdd(d, k, v)
}

func recall(d: in ConcurrentDict[String, String], k: in String): String {
  var found = "?"
  if dictTryGetValue(d, k, found) {
    found
  } else {
    "none"
  }
}

func recallInt(d: in ConcurrentDict[String, Int], k: in String): Int {
  var found = 0
  if dictTryGetValue(d, k, found) {
    found
  } else {
    -1
  }
}

func guarded(g: in Gate): Int {
  monitorEnter(g)
  g.hits = g.hits + 1
  monitorExit(g)
  g.hits
}

func main(): Int {
  val d: ConcurrentDict[String, String] = newDict()
  println(remember(d, "a", "one"))
  println(remember(d, "a", "two"))
  println(recall(d, "a"))
  println(recall(d, "b"))
  val n: ConcurrentDict[String, Int] = newDict()
  dictTryAdd(n, "a", 7)
  println(recallInt(n, "a"))
  println(recallInt(n, "zz"))
  val g = Gate(hits = 0)
  println(guarded(g))
  println(guarded(g))
  val q: ConcurrentQ[String] = newQueueOf()
  queueEnqueue(q, "x")
  queueEnqueue(q, "y")
  println(queueSize(q))
  return 0
}
