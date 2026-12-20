//! nested.l - records and unions whose fields are records and unions, and nested constructor patterns, lowered from TIR on
//! dotnet (docs/70 phase 4c, D962); `msil-via-tir-e2e.sh` runs it both ways.
package NestedViaTirMsil

record Pt {
  x: Int
  y: Int
}

union Leaf {
  case Num(n: Int)
  case Pair(a: Pt, b: Pt)
  case Nothing
}

record Holder {
  name: String
  leaf: Leaf
  at: Pt
}

union Wrapper {
  case Boxed(inner: Leaf)
  case Plain(h: Holder)
}

func leafSum(l: in Leaf): Int {
  match l {
    case Num(n) -> n
    case Pair(a, b) -> a.x + a.y + b.x + b.y
    case Nothing -> -1
  }
}

func sumOf(w: in Wrapper): Int {
  match w {
    case Boxed(Num(n)) -> n
    case Boxed(Pair(a, b)) -> a.x + a.y + b.x + b.y
    case Boxed(Nothing) -> -1
    case Plain(h) -> leafSum(h.leaf) * h.at.x + h.at.y
  }
}

func make(k: in Int): Wrapper {
  if k == 0 {
    Boxed(inner = Num(n = 5))
  } else if k == 1 {
    Boxed(inner = Pair(a = Pt(x = 1, y = 2), b = Pt(x = 3, y = 4)))
  } else if k == 2 {
    Boxed(inner = Nothing)
  } else if k == 3 {
    Plain(h = Holder(name = "h", leaf = Num(n = 6), at = Pt(x = 7, y = 8)))
  } else {
    Plain(h = Holder(name = "g", leaf = Nothing, at = Pt(x = 9, y = 10)))
  }
}

func main(): Unit {
  println(sumOf(make(0)))
  println(sumOf(make(1)))
  println(sumOf(make(2)))
  println(sumOf(make(3)))
  println(sumOf(make(4)))
}
