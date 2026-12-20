//! funcrefs.l - a bare function used as a value lowered from TIR on dotnet (docs/70 phase 4c part 15): `apply(double, 5)`, a function bound to a
//! `val` of function type, two parameters, a `Unit` function in a list of actions, and a string function.  The closure forwards to the function
//! over the erased delegate ABI, as the AST lowering's thunk does.  `msil-via-tir-e2e.sh` runs it both ways.
package FuncRefsViaTirMsil

func double(n: Int): Int {
  n * 2
}

func add(a: Int, b: Int): Int {
  a + b
}

func shout(s: String): String {
  s + "!"
}

func note(n: Int): Unit {
  println("note ${n}")
}

func apply(f: (Int) -> Int, x: Int): Int {
  f(x)
}

func apply2(f: (Int, Int) -> Int, x: Int, y: Int): Int {
  f(x, y)
}

func viaRef(): Int {
  apply(double, 5)
}

func stored(): Int {
  val f: (Int) -> Int = double
  f(7)
}

func twoArgs(): Int {
  apply2(add, 3, 4)
}

func strings(): String {
  val g: (String) -> String = shout
  g("hey")
}

func actions(): Unit {
  val a: (Int) -> Unit = note
  a(1)
  a(2)
}

func main(): Int {
  println(viaRef())
  println(stored())
  println(twoArgs())
  println(strings())
  actions()
  return 0
}
