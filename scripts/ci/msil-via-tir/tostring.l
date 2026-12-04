//! tostring.l - `toString` of each scalar, interpolation of numbers and `println` of floating point lowered from TIR on
//! dotnet (docs/70 phase 4c, D964); `msil-via-tir-e2e.sh` runs it both ways.
package ToStringViaTirMsil

func ints(n: in Int): String {
  toString(n) + "," + toString(0 - n)
}

func longs(n: in Long): String {
  toString(n * 1000000000)
}

func flags(a: in Bool): String {
  toString(a) + toString(not a)
}

func letter(c: in Char): String {
  toString(c)
}

func floats(d: in Double, f: in Float): String {
  toString(d) + "/" + toString(f)
}

func line(n: in Int, s: in String): String {
  "n=${n} s=${s} half=${n.toDouble() / 2.0}"
}

func main(): Unit {
  println(ints(7))
  println(longs(5))
  println(flags(true))
  println(letter('q'))
  println(floats(1.5, 2.25.toFloat()))
  println(line(3, "x"))
  println(3.14)
  println(0.1 + 0.2)
  println(1.0e10)
}
