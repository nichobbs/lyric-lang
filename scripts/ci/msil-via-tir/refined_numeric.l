package RefinedNumericFixture

type Level = Long range 0 ..= 100
type Ratio = Double range 0.0 ..= 1.0
type Scale = Float range 0.0 ..= 2.0

func clampUp(x: in Long): Long {
  val l: Long range 0 ..= 100 = x
  l + 1
}

func halve(x: in Double): Double {
  val r: Double range 0.0 ..= 1.0 = x
  r / 2.0
}

func widen(x: in Float): Float {
  val s: Float range 0.0 ..= 2.0 = x
  s * 2.0
}

func shifted(x: in Long): Long {
  val n: Long range -5 ..= 5 = x
  n * 2
}

func below(x: in Double): Double {
  val r: Double range 0.0 ..< 1.0 = x
  r + 1.0
}

func main(): Int {
  println(toString(clampUp(41)))
  println(toString(halve(0.5)))
  println(toString(widen(1.5)))
  println(toString(clampUp(100) > 100))
  println(toString(shifted(-5)))
  println(toString(below(0.999)))
  println(toString(halve(1.5)))
  0
}
