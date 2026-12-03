//! unions.l - unions and patterns lowered from TIR on dotnet (docs/70 phase 4c, D961): cases with and without
//! payloads, `match` with bindings, guards, nested record patterns; `msil-via-tir-e2e.sh` runs it both ways.
package UnionsViaTirMsil

record Pt {
  x: Int
  y: Int
}

union Shape {
  case Circle(r: Int)
  case Rect(w: Int, h: Int)
  case Dot(at: Pt)
  case Empty
}

func area(s: in Shape): Int {
  match s {
    case Circle(r) -> 3 * r * r
    case Rect(w, h) -> w * h
    case Dot(Pt { x, y }) -> x + y
    case Empty -> 0
  }
}

func describe(s: in Shape): String {
  match s {
    case Circle(r) if r > 10 -> "big circle"
    case Circle(_) -> "circle"
    case Rect(w, h) if w == h -> "square"
    case Rect(_, _) -> "rect"
    case Dot(_) -> "dot"
    case Empty -> "empty"
  }
}

func make(n: in Int): Shape {
  if n == 0 {
    Empty
  } else if n == 1 {
    Circle(r = 2)
  } else if n == 2 {
    Rect(w = 3, h = 4)
  } else {
    Dot(at = Pt(x = n, y = 1))
  }
}

func isEmpty(s: in Shape): Bool {
  match s {
    case Empty -> true
    case _ -> false
  }
}

func main(): Unit {
  println(area(Circle(r = 3)))
  println(area(Rect(w = 4, h = 5)))
  println(area(Dot(at = Pt(x = 7, y = 8))))
  println(area(Empty))
  println(describe(Circle(r = 11)))
  println(describe(Circle(r = 2)))
  println(describe(Rect(w = 3, h = 3)))
  println(describe(Rect(w = 3, h = 4)))
  println(describe(make(5)))
  println(describe(make(0)))
  println(area(make(2)))
  println(isEmpty(make(0)))
  println(isEmpty(make(1)))
}
