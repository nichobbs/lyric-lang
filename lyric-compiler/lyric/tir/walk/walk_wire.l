//! walk_wire.l - the order in which a wire's `bootstrap` builds its members (D1444).
package Lyric.Tir.Walk

import Std.Core
import Std.Collections
import Lyric.Symbols
import Lyric.Tir

/// The indices of the members of `w` that the initialiser of member `i` reads when it runs, in the order they are first met.  A
/// read inside a lambda body is not one: the lambda runs later, when every member exists.
func wireEagerReads(w: in TWireDecl, index: in Map[Int, Int], i: in Int): List[Int] {
  val res: List[Int] = newList()
  val init = match w.members[i].init { case Some(x) -> x; case None -> return res }
  val walker = newWalker(
    pre = { e: TExpr -> match e.kind { case XLambda(_, _, _) -> Some(value = e); case _ -> None } },
    post = { e: TExpr ->
      match e.kind {
        case XGlobal(sym, _) -> match mapGet(index, sym.id) {
          case Some(j) -> if j != i and not res.contains(j) { res.add(j) }
          case None -> ()
        }
        case _ -> ()
      }
      e
    }
  )
  val _ = walkExpr(walker, init)
  res
}

/// The order `bootstrap` builds the members of `w` in, as indices into `w.members`: a member after every member its initialiser reads
/// (Kahn's algorithm, ties in declaration order, so a wire without forward reads keeps its source order).  `Err` names the members
/// left in a cycle, which the type checker reports as T0235 first.
pub func wireBuildOrder(w: in TWireDecl): Result[List[Int], List[String]] {
  val n = w.members.count
  val index: Map[Int, Int] = newMap()
  var i = 0
  while i < n {
    index.add(w.members[i].sym.id, i)
    i = i + 1
  }
  val deps: List[List[Int]] = newList()
  val indeg: List[Int] = newList()
  i = 0
  while i < n {
    val d = wireEagerReads(w, index, i)
    deps.add(d)
    indeg.add(d.count)
    i = i + 1
  }
  val queue: List[Int] = newList()
  i = 0
  while i < n {
    if indeg[i] == 0 {
      queue.add(i)
    }
    i = i + 1
  }
  var head = 0
  while head < queue.count {
    val cur = queue[head]
    var r = 0
    while r < n {
      if deps[r].contains(cur) {
        indeg[r] = indeg[r] - 1
        if indeg[r] == 0 {
          queue.add(r)
        }
      }
      r = r + 1
    }
    head = head + 1
  }
  if queue.count < n {
    val stuck: List[String] = newList()
    i = 0
    while i < n {
      if not queue.contains(i) {
        stuck.add(w.members[i].name)
      }
      i = i + 1
    }
    return Err(error = stuck)
  }
  Ok(value = queue)
}
