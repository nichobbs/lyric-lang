//! never_join.l - an operand that never yields (a call of a `Never` function) where a value is wanted lowers from TIR on dotnet
//! (docs/70 phase 4c part 16, D1310): as a branch of an `if` or `match` whose value is used, as a `val` initializer, as an argument
//! and as a condition.  The AST lowering gives such a branch the zero value of the type and loses the other branch (#9874), so
//! `msil-via-tir-e2e.sh` checks the output the program is specified to print.
package NeverJoinViaTirMsil

import Std.Core

func fail(msg: in String): Never {
  panic(msg)
}

func pick(ok: in Bool): Int {
  if ok {
    7
  } else {
    fail("no")
  }
}

func viaLet(ok: in Bool): Int {
  val x: Int = if ok { 3 } else { fail("let") }
  x + 1
}

func viaMatch(n: in Int): String {
  match n {
    case 0 -> "zero"
    case 1 -> "one"
    case _ -> fail("big")
  }
}

func both(ok: in Bool): Int {
  val r = if ok { fail("a") } else { fail("b") }
  r
}

func arg(ok: in Bool): Int {
  toInt(if ok { 5 } else { fail("arg") })
}

func toInt(n: in Int): Int = n * 2

func cond(): Int {
  var i = 0
  while i < 3 {
    i = i + 1
  }
  if fail("cond") {
    1
  } else {
    2
  }
}

func main(): Int {
  println(toString(pick(true)))
  println(toString(viaLet(true)))
  println(viaMatch(1))
  println(toString(arg(true)))
  println(toString(cond()))
  0
}
