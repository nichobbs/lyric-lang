//! propagate_operand.l - a `?` that is not the first operand of a call returns with an operand on the evaluation stack,
//! which CIL does not allow: the hoist pass binds the operands ahead of it to locals, so the function lowers from TIR
//! (docs/70 phase 4c, D972, D1169); `msil-via-tir-e2e.sh` runs it both ways.
package PropagateOperandViaTirMsil

func parse(s: in String): Result[Int, String] {
  if s == "x" { Err(error = "bad x") } else { Ok(value = 7) }
}

func add(a: in Int, b: in Int): Int {
  a + b
}

func sumOf(a: in String, b: in String): Result[Int, String] {
  Ok(value = add(parse(a)?, parse(b)?))
}

func main(): Unit {
  match sumOf("1", "2") {
    case Ok(v) -> println(v)
    case Err(e) -> println(e)
  }
  match sumOf("1", "x") {
    case Ok(v) -> println(v)
    case Err(e) -> println(e)
  }
}
