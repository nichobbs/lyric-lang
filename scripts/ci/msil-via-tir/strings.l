//! strings.l - `String` values, `+`, comparison, interpolation and `println` lowered from TIR on dotnet
//! (docs/70 phase 4c, D961); `msil-via-tir-e2e.sh` runs it both ways.
package StringsViaTirMsil

func greet(name: in String): String {
  "Hello, " + name
}

func twice(s: in String): String {
  s + s
}

func sign(n: in Int): String {
  if n < 0 {
    "neg"
  } else if n == 0 {
    "zero"
  } else {
    "pos"
  }
}

func describe(s: in String): String {
  match s {
    case "a" -> "first"
    case "b" -> "second"
    case _ -> "other"
  }
}

func order(a: in String, b: in String): Int {
  if a < b {
    -1
  } else if a == b {
    0
  } else {
    1
  }
}

func joined(n: in Int): String {
  var out = ""
  for i in 0 .. n {
    out = out + sign(i - 1) + ","
  }
  out
}

func shout(s: in String): String {
  "${s}!"
}

func main(): Unit {
  println(greet("world"))
  println(twice("ab"))
  println(sign(-5))
  println(sign(0))
  println(sign(7))
  println(describe("a"))
  println(describe("b"))
  println(describe("zzz"))
  println(order("abc", "abd"))
  println(order("abc", "abc"))
  println(order("b", "a"))
  println(joined(3))
  println(shout("hey"))
  println("a" == "a")
  println("a" == "b")
  println('x')
  println(true)
  println()
}
