//! enums.l - enums lowered from TIR on dotnet (docs/70 phase 4c, D961): the cases as ordinals, `match` and `==`;
//! `msil-via-tir-e2e.sh` runs it both ways.
package EnumsViaTirMsil

enum Color {
  case Red
  case Green
  case Blue
}

func name(c: in Color): String {
  match c {
    case Red -> "red"
    case Green -> "green"
    case Blue -> "blue"
  }
}

func next(c: in Color): Color {
  match c {
    case Red -> Green
    case Green -> Blue
    case Blue -> Red
  }
}

func isRed(c: in Color): Bool {
  c == Red
}

func main(): Unit {
  println(name(Red))
  println(name(next(Red)))
  println(name(next(next(Green))))
  println(isRed(Red))
  println(isRed(Blue))
  println(next(Blue) == Red)
}
