//! slicegeneric.l - a slice of a closed generic union (`slice[Option[Int]]`, `slice[Result[Int, String]]`) lowered from TIR on dotnet
//! (docs/70 phase 4c part 15): the AST lowering's List-backed slice of class elements, read through `IList`, as for a record or union element.
//! `msil-via-tir-e2e.sh` runs it both ways.
package SliceGenericViaTirMsil

import Std.Core

func total(xs: in slice[Option[Int]]): Int {
  var n = 0
  for x in xs {
    match x {
      case Some(v) -> { n = n + v }
      case None -> { () }
    }
  }
  n
}

func firstOk(xs: in slice[Result[Int, String]]): Int {
  match xs[0] {
    case Ok(v) -> v
    case Err(_) -> -1
  }
}

func count(xs: in slice[Option[Int]]): Int {
  xs.length
}

func main(): Int {
  val xs: slice[Option[Int]] = [Some(value = 1), None, Some(value = 5)]
  println(total(xs))
  println(count(xs))
  val rs: slice[Result[Int, String]] = [Ok(value = 7), Err(error = "no")]
  println(firstOk(rs))
  return 0
}
