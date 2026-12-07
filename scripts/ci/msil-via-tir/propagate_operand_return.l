//! propagate_operand_return.l - a `return` inside an `if` branch or a `match` arm that is an operand behind another operand,
//! lowered from TIR on dotnet with the operands ahead of it bound to locals first (docs/70 phase 4c, D1169).  The AST
//! lowering emits invalid IL for both (`InvalidProgramException`), so `msil-via-tir-e2e.sh` builds it only through the TIR.
package PropagateOperandReturnViaTirMsil

func parse(s: in String): Result[Int, String] {
  if s == "x" { Err(error = "bad " + s) } else { Ok(value = 7) }
}

func add(a: in Int, b: in Int): Int {
  a + b
}

func viaIf(a: in Int, c: in Bool): Int {
  add(a, if c { return 100 } else { 2 })
}

func viaMatch(a: in String, b: in String): Result[Int, String] {
  Ok(
    value = add(
      parse(a)?,
      match parse(b) {
        case Ok(v) -> v
        case Err(e) -> return Err(error = e)
      }
    )
  )
}

func show(r: in Result[Int, String]): Unit {
  match r {
    case Ok(v) -> println(v)
    case Err(e) -> println(e)
  }
}

func main(): Unit {
  println(viaIf(1, false))
  println(viaIf(1, true))
  show(viaMatch("1", "2"))
  show(viaMatch("1", "x"))
  show(viaMatch("x", "2"))
}
