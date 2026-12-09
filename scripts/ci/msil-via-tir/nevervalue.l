//! nevervalue.l - a value of type `Never` used as a value of another type lowered from TIR on dotnet (docs/70 phase 4c part 15): `None?` and
//! `Err(..)?` always return early, so the `.length` read of their value is unreachable, as is the rest of a branch.  The operand ends the path
//! and a dummy value of the target type keeps the stack typed for the code after it.  `msil-via-tir-e2e.sh` runs it both ways.
package NeverValueViaTirMsil

import Std.Core

func noneMemberRead(fail: in Bool): Option[Int] {
  if fail {
    val s = None?
    return Some(value = s.length)
  }
  Some(value = 7)
}

func errMemberRead(fail: in Bool): Result[Int, String] {
  if fail {
    val s = Err(error = "stop")?
    return Ok(value = s.length)
  }
  Ok(value = 5)
}

func ifBranchesAllErr(c: in Bool): Result[Int, String] {
  val s = (if c { Err(error = "then") } else { Err(error = "else") })?
  Ok(value = s.length)
}

func show(r: in Option[Int]): String {
  match r {
    case Some(v) -> "some " + toString(v)
    case None -> "none"
  }
}

func showR(r: in Result[Int, String]): String {
  match r {
    case Ok(v) -> "ok " + toString(v)
    case Err(e) -> "err " + e
  }
}

func main(): Int {
  println(show(noneMemberRead(true)))
  println(show(noneMemberRead(false)))
  println(showR(errMemberRead(true)))
  println(showR(errMemberRead(false)))
  println(showR(ifBranchesAllErr(true)))
  println(showR(ifBranchesAllErr(false)))
  return 0
}
