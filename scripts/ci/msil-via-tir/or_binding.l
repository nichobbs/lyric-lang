//! or_binding.l - an or-pattern whose alternatives bind a name, in case patterns of a generic union: the lowering does not
//! cover it, so that function stays on the AST path and the program prints what the AST path's does (docs/70 phase 4c,
//! D972); `msil-via-tir-e2e.sh` runs it both ways and requires the fallback.
package OrBindingViaTirMsil

func pick(r: in Result[Int, Int]): Int {
  match r {
    case Ok(x) | Err(x) -> x + 1
  }
}

func main(): Unit {
  println(pick(Ok(value = 4)))
  println(pick(Err(error = 9)))
}
