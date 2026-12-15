//! byref_before_exit.l - an `out` or `inout` local ahead of an argument that returns (`?`) or awaits: the argument is evaluated on an empty
//! stack, then the address is taken, so the call lowers from TIR (docs/70 phase 4c part 25, D1441).
package ByrefBeforeExitViaTirMsil

func noteOk(n: in Int): Result[Int, String] {
  Ok(value = n)
}

func noteErr(): Result[Int, String] {
  Err(error = "bad")
}

func setTo(x: inout Int, v: in Int): Unit {
  x = v
}

func putOut(x: out Int, v: in Int): Unit {
  x = v
}

func viaInout(): Result[Int, String] {
  var x = 1
  setTo(x, noteOk(7)?)
  Ok(value = x)
}

func viaOut(): Result[Int, String] {
  var x = 0
  putOut(x, noteOk(4)?)
  Ok(value = x)
}

func failing(): Result[Int, String] {
  var x = 1
  setTo(x, noteErr()?)
  Ok(value = x)
}

async func eight(): Int {
  return 8
}

async func viaAwait(): Int {
  var x = 1
  setTo(x, await eight())
  x
}

func show(r: in Result[Int, String]): String {
  match r {
    case Ok(v) -> "ok " + toString(v)
    case Err(e) -> "err " + e
  }
}

func main(): Int {
  println(show(viaInout()))
  println(show(viaOut()))
  println(show(failing()))
  println(toString(await viaAwait()))
  0
}
