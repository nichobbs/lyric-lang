//! propagate_operand_nested.l - a `?` in an interpolation part and in an element assignment, behind other operands, lowered
//! from TIR on dotnet with the operands ahead of it bound to locals first (docs/70 phase 4c, D1169); `msil-via-tir-e2e.sh`
//! runs it both ways.
package PropagateOperandNestedViaTirMsil

import Std.Collections

func parse(s: in String): Result[Int, String] {
  if s == "x" { Err(error = "bad " + s) } else { Ok(value = 7) }
}

func viaInterp(a: in String, b: in String): Result[String, String] {
  Ok(value = "sum=" + toString(parse(a)?) + "/" + toString(parse(b)?))
}

func viaElement(a: in String): Result[Int, String] {
  val xs: List[Int] = newList()
  xs.add(1)
  xs.add(2)
  xs.add(3)
  xs[1] = parse(a)?
  Ok(value = xs[0] + xs[1] + xs[2])
}

func show(r: in Result[Int, String]): Unit {
  match r {
    case Ok(v) -> println(v)
    case Err(e) -> println(e)
  }
}

func main(): Unit {
  match viaInterp("1", "2") {
    case Ok(v) -> println(v)
    case Err(e) -> println(e)
  }
  match viaInterp("1", "x") {
    case Ok(v) -> println(v)
    case Err(e) -> println(e)
  }
  show(viaElement("1"))
  show(viaElement("x"))
}
