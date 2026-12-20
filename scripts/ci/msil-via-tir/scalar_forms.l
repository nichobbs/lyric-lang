//! scalar_forms.l - `print` of a scalar that is not a `String`, `xor` of two `Bool`s, and a `String + x` whose `x` is a range subtype
//! lower from TIR (docs/70 phase 4c part 25, D1442).
package ScalarFormsViaTirMsil

type Age = Int range 0 ..= 150

func flip(a: in Bool, b: in Bool): Bool {
  a xor b
}

func main(): Int {
  print(42)
  print(true)
  print(1.5)
  print("\n")
  println(toString(flip(true, false)))
  println(toString(flip(true, true)))
  val age = Age.from(42)
  println("age " + age)
  0
}
