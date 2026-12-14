//! let_ctor.l - `val Only(n, hue) = t`, a constructor pattern of a union with one case, lowers from TIR (docs/70 phase 4c part 23, D1418): the
//! pattern's case test has a failure branch the checker guarantees is never taken, and the lowering gives it a panic.
package LetCtorViaTirMsil

enum Hue {
  case red
  case green
}

union Tagged {
  case Only(n: Int, hue: Hue)
}

func code(h: in Hue): Int {
  match h {
    case Hue.red -> 1
    case Hue.green -> 2
  }
}

func destructure(t: in Tagged): Int {
  val Only(n, red) = t
  n + code(red) * 10
}

func main(): Int {
  println(toString(destructure(Only(n = 40, hue = Hue.green))))
  println(toString(destructure(Only(n = 40, hue = Hue.red))))
  0
}
