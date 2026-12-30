//! Public functions over `Inv.Types.Counter`, a type of another package.
package Inv.Api

import Std.Core
import Std.Collections
import Inv.Types

pub func readCount(c: in Counter): Int {
  c.count
}

pub func makeBroken(): Counter {
  val c = newCounter(1)
  c.count = -5
  c
}

pub func breakInPlace(c: inout Counter) {
  c.count = -2
}

pub func untouched(c: inout Counter): Int {
  c.count
}

pub func readCell[T](c: in Cell[T]): Int {
  c.n
}

pub func makeBrokenCell(): Cell[String] {
  val c = newCell(1, "x")
  c.n = -4
  c
}

pub func breakCell(c: inout Cell[String]) {
  c.n = -6
}

// Values held inside `Option`, `Result`, tuples and union payloads are checked (D1652).
pub func readOption(c: in Option[Counter]): Int {
  match c {
    case Some(v) -> v.count
    case None -> 0
  }
}

pub func readResult(c: in Result[Counter, String]): Int {
  match c {
    case Ok(v) -> v.count
    case Err(_) -> 0
  }
}

pub func readErr(c: in Result[String, Counter]): Int {
  match c {
    case Ok(_) -> 0
    case Err(v) -> v.count
  }
}

pub func readPair(p: in (Int, Counter)): Int {
  val (tag, c) = p
  tag + c.count
}

pub func readChain(c: in Chain): Int {
  match c {
    case Leaf(h) -> h.count
    case Empty -> 0
    case More(_) -> -1
  }
}

/// Collections are not checked: constant work per crossing is the rule.
pub func readList(cs: in List[Counter]): Int {
  cs.count
}

pub func brokenOption(): Option[Counter] {
  Some(value = makeBrokenInternal())
}

pub func brokenPair(): (Int, Option[Counter]) {
  (1, Some(value = makeBrokenInternal()))
}

pub func breakOption(c: inout Option[Counter]) {
  match c {
    case Some(v) -> v.count = -7
    case None -> ()
  }
}

func makeBrokenInternal(): Counter {
  val c = newCounter(1)
  c.count = -8
  c
}
