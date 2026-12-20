//! generics.l - generic functions called at concrete types lowered from `Tir.Mono` instances on dotnet (docs/70 phase 4c,
//! D975): an instance at `Int`, `String` and a record, an instance that calls another instance, a recursive instance, a
//! generic over `Option`, and a generic whose instance returns `Option[U]` (#9555); `msil-via-tir-e2e.sh` runs it both ways.
package GenericsViaTirMsil

import Std.Core

record Point {
  x: Int
  y: Int
}

func ident[T](v: in T): T {
  v
}

func pick[T](flag: in Bool, a: in T, b: in T): T {
  if flag {
    a
  } else {
    b
  }
}

func twice[T](v: in T): T {
  ident(ident(v))
}

func wrap[T](v: in T): Option[T] {
  Some(value = v)
}

func orDefault[T](o: in Option[T], d: in T): T {
  match o {
    case Some(v) -> v
    case None -> d
  }
}

func countDown[T](v: in T, n: in Int): T {
  if n <= 0 {
    v
  } else {
    countDown(v, n - 1)
  }
}

func sumPoints(a: in Point, b: in Point): Point {
  Point(x = a.x + b.x, y = a.y + b.y)
}

func main(): Unit {
  println(ident(41) + 1)
  println(ident("s") + "t")
  println(pick(true, 1, 2))
  println(pick(false, "a", "b"))
  println(twice(7))
  println(twice("tw"))
  println(orDefault(wrap(5), 0))
  println(orDefault(wrap("w"), "none"))
  val none: Option[Int] = None
  println(orDefault(none, -1))
  println(countDown(3, 4))
  val p = pick(true, Point(x = 1, y = 2), Point(x = 3, y = 4))
  println(sumPoints(p, ident(Point(x = 10, y = 20))).y)
}
