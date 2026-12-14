//! generic_instance_try.l - a generic function whose body has a `?` inside an operand that follows another operand (`firstOf([x, y], ok(1)?)`)
//! lowers from TIR at every instance: the instances homed in the user's package are placed from the hoisted package, so their returns evaluate
//! on an empty stack (docs/70 phase 4c part 23, D1417).
package GenericInstanceTryViaTirMsil

func ok(n: in Int): Result[Int, String] {
  Ok(value = n)
}

func firstOf[T](xs: in array[2, T], k: in Int): T {
  xs[k]
}

func viaTry[T](x: in T, y: in T): Result[T, String] {
  Ok(value = firstOf([x, y], ok(1)?))
}

func viaLocal[T](x: in T, y: in T): Result[T, String] {
  val k = ok(1)?
  Ok(value = firstOf([x, y], k))
}

func main(): Int {
  match viaTry(3, 4) { case Ok(v) -> println(toString(v)); case Err(e) -> println(e) }
  match viaTry("a", "b") { case Ok(v) -> println(v); case Err(e) -> println(e) }
  match viaLocal(5, 6) { case Ok(v) -> println(toString(v)); case Err(e) -> println(e) }
  0
}
