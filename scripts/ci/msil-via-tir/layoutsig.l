//! layoutsig.l - a layout instance (`Handle[UInt]`) named by a signature, a field and a type argument (#10291).
package LayoutSig

import Std.Core
import Std.Collections

pub record Handle[T] {
  value: T
}

pub interface Labelled {
  func label(self: in Self): String
}

impl[T] Labelled for Handle[T] {
  func label(self: in Handle[T]): String = "<" + toString(self.value) + ">"
}

pub interface Swapper {
  func pick(self: in Self, h: in Handle[UInt]): Handle[UInt]
}

pub record Holder {
  h: Handle[UInt]
}

pub record Same {
  keep: Bool
}

impl Swapper for Same {
  func pick(self: in Same, h: in Handle[UInt]): Handle[UInt] = if self.keep { h } else { Handle(value = 7u32) }
}

pub record Pair {
  first: Handle[UInt]
  second: Int
}

val fixed: Handle[UInt] = Handle(value = 4000000000u32)

async func later(): Handle[UInt] = Handle(value = 3000000002u32)

pub union Carrier {
  case Carry(h: Handle[UInt])
  case Nothing
}

func makeHandle(): Handle[UInt] = Handle(value = 3000000000u32)

func take(h: in Handle[UInt]): String = h.label()

func choose(s: in Swapper, h: in Handle[UInt]): String = s.pick(h).label()

func describe(c: in Carrier): String = match c { case Carry(h) -> h.label(); case Nothing -> "-" }

func main(): Int {
  println(take(makeHandle()))
  println(makeHandle().label())
  val x = Holder(h = makeHandle())
  println(x.h.label())
  println(choose(Same(keep = true), x.h))
  println(choose(Same(keep = false), x.h))
  println(describe(Carry(h = makeHandle())))
  println(describe(Nothing))
  val l: List[Handle[UInt]] = newList()
  l.add(makeHandle())
  println(l[0].label())
  val op: Option[Handle[UInt]] = Some(value = makeHandle())
  match op {
    case Some(h) -> println(h.label())
    case None -> println("none")
  }
  val p = Pair(first = makeHandle(), second = 1)
  match p {
    case Pair { first = f } -> println(f.label())
  }
  println(p.copy(second = 2).first.label())
  println(fixed.label())
  println((await later()).label())
  0
}
