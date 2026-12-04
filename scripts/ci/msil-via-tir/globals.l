//! globals.l - module-level `val`s read from TIR on dotnet (docs/70 phase 4c, D965); `msil-via-tir-e2e.sh` runs it both
//! ways.
package GlobalsViaTirMsil

val limit: Int = 100
val greeting: String = "hi"
val ratio: Double = 2.5
val big: Long = 5000000000

func clamp(x: in Int): Int {
  if x > limit { limit } else { x }
}

func hello(name: in String): String {
  greeting + " " + name
}

func scaled(x: in Double): Double {
  x * ratio
}

func main(): Unit {
  println(clamp(150))
  println(clamp(7))
  println(hello("there"))
  println(scaled(2.0))
  println(big + 1)
}
