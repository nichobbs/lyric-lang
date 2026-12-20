//! float_patterns_lists.l - range patterns on `Double` and `Float` (a NaN matches none), a constant pattern on a float, and `List.toList` and
//! `List.remove` lower from the typed IR (docs/70 phase 4c part 22, #10047).
package FloatPatternsListsViaTirMsil

import Std.Collections

val half: Double = 0.5

func band(x: in Double): Int {
  match x {
    case 0.0 ..= 1.0 -> 1
    case 1.0 .. 2.0 -> 2
    case _ -> 0
  }
}

func bandF(x: in Float): Int {
  match x {
    case 0.0 ..= 1.0 -> 1
    case _ -> 0
  }
}

func isHalf(x: in Double): Bool {
  match x {
    case @half -> true
    case _ -> false
  }
}

func copyAndRemove(): Int {
  val xs: List[Int] = [1, 2, 3, 2]
  val ys = xs.toList()
  val removed = ys.remove(2)
  val absent = ys.remove(9)
  ys.add(7)
  if removed and not absent { xs.count * 10 + ys.count } else { 0 }
}

func main(): Int {
  val nan = 0.0 / 0.0
  println(band(0.5))
  println(band(1.0))
  println(band(2.0))
  println(band(nan))
  println(bandF(1.0))
  println(isHalf(0.5))
  println(isHalf(nan))
  println(copyAndRemove())
  0
}
