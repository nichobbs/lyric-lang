//! await_tuple_first.l - an `if` or `match` operand whose arm awaits, as the first element of a tuple, lowers from TIR (docs/70 phase 4c part 23,
//! D1424): the lowerings create the tuple before its elements, so the await-hoist pass binds the first element ahead of the statement as it does
//! a list literal's (D1414).
package AwaitTupleFirstViaTirMsil

async func five(): Int {
  return 5
}

func optValue(a: in Option[Int]): Int {
  match a {
    case Some(v) -> v
    case None -> 1000
  }
}

func pairValue(p: in (Option[Int], Int)): Int {
  val (o, n) = p
  optValue(o) + n
}

async func ifFirst(c: in Bool): Int {
  pairValue((if c { None } else { Some(await five()) }, 1))
}

async func matchFirst(k: in Int): Int {
  pairValue((match k { case 0 -> None; case _ -> Some(await five()) }, 2))
}

async func run(): Int {
  val a = await ifFirst(true)
  val b = await ifFirst(false)
  val c = await matchFirst(0)
  val d = await matchFirst(1)
  println(toString(a))
  println(toString(b))
  println(toString(c))
  println(toString(d))
  return 0
}

func main(): Int {
  await run()
}
