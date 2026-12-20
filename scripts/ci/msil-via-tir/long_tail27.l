//! long_tail27.l - the singles of the strict census that the typed IR lowers (docs/70 phase 4c part 27, D1453): a `Never` operand of an
//! interpolation and of a tuple, `spawn` of an operand that is not a call, a record pattern of a generic record of the build, an `inout Self`
//! record field the callee reaches by another path, and an `inout` parameter a lambda captures.
package LongTail27ViaTirMsil

record Box[T] {
  value: T
  n: Int
}

ref record Acc {
  var n: Int
}

ref record Holder {
  var v: Acc
}

interface Stepper {
  func step(self: in Self, x: inout Self, h: in Holder): Int
}

impl Stepper for Acc {
  func step(self: in Self, x: inout Self, h: in Holder): Int {
    x = Acc(n = x.n + 1)
    h.v = Acc(n = h.v.n + 10)
    x.n
  }
}

func errInterpolated(fail: in Bool): Result[Int, String] {
  if fail {
    val s = "v=${Err(error = "interp")?}"
    return Ok(value = s.length)
  }
  Ok(value = 1)
}

func errTuple(fail: in Bool): Result[Int, String] {
  if fail {
    val (unused, n) = (Err(error = "tuple")?, 1)
    return Ok(value = n)
  }
  Ok(value = 1)
}

func spawnIf(): Int {
  scope {
    val t = spawn if true { var x = 0; val inner = { -> x = x + 4 }; inner(); val r: Int = x; r } else { 0 }
    val v: Int = await t
    return v
  }
}

func boxSum(b: in Box[Int]): Int {
  match b {
    case Box { value, n } -> value + n
  }
}

func boxName(b: in Box[String]): String {
  match b {
    case Box { value, n = 2 } -> value
    case _ -> "other"
  }
}

func captureThenWrite(x: inout Int): Int {
  val g = { -> x }
  x = 5
  g()
}

func main(): Unit {
  match errInterpolated(true) {
    case Ok(v) -> println("ok")
    case Err(e) -> println(e)
  }
  match errTuple(true) {
    case Ok(v) -> println("ok")
    case Err(e) -> println(e)
  }
  println(toString(spawnIf()))
  println(toString(boxSum(Box(value = 1, n = 2))))
  println(boxName(Box(value = "s", n = 2)))
  println(boxName(Box(value = "s", n = 3)))
  val h = Holder(v = Acc(n = 0))
  println(toString(h.v.step(h.v, h)))
  println(toString(h.v.n))
  var k = 1
  println(toString(captureThenWrite(k)))
  println(toString(k))
}
