//! propagate_operand_nested.l - a `return` and a `?` in nested operand positions (an `if` branch, a `match` arm, an
//! interpolation part, an element assignment) lowered from TIR on dotnet, with the operands ahead of them bound to locals
//! first (docs/70 phase 4c, D1169); `msil-via-tir-e2e.sh` runs it both ways.
package PropagateOperandNestedViaTirMsil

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

func viaInterp(a: in String, b: in String): Result[String, String] {
  Ok(value = "sum=" + toString(parse(a)?) + "/" + toString(parse(b)?))
}

func viaElement(a: in String): Result[Int, String] {
  var xs = [1, 2, 3]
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
  println(viaIf(1, false))
  println(viaIf(1, true))
  show(viaMatch("1", "2"))
  show(viaMatch("1", "x"))
  show(viaMatch("x", "2"))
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
