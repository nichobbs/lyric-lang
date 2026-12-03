//! options.l - the standard library's generic `Option` and `Result` (and an in-bundle generic union) built, passed,
//! matched and propagated with `?` from TIR on dotnet (docs/70 phase 4c, D972); `msil-via-tir-e2e.sh` runs it both ways.
package OptionsViaTirMsil

union Tree[T] {
  case Leaf
  case Node(value: T, rest: Tree[T])
}

func half(n: in Int): Option[Int] {
  if n % 2 == 0 {
    Some(value = n / 2)
  } else {
    None
  }
}

func name(n: in Int): Option[String] {
  if n > 0 { Some(value = "n" + toString(n)) } else { None }
}

func orZero(o: in Option[Int]): Int {
  match o {
    case Some(v) -> v
    case None -> 0
  }
}

func parse(s: in String): Result[Int, String] {
  if s == "one" {
    Ok(value = 1)
  } else if s == "two" {
    Ok(value = 2)
  } else {
    Err(error = "bad " + s)
  }
}

func addParsed(a: in String, b: in String): Result[Int, String] {
  val x = parse(a)?
  val y = parse(b)?
  Ok(value = x + y)
}

func quarter(n: in Int): Option[Int] {
  val h = half(n)?
  half(h)
}

func describe(r: in Result[Int, String]): String {
  match r {
    case Ok(v) -> "ok " + toString(v)
    case Err(e) -> "err " + e
  }
}

func unit(ok: in Bool): Result[Unit, String] {
  if ok { Ok(value = ()) } else { Err(error = "no") }
}

func depth(t: in Tree[Int]): Int {
  match t {
    case Leaf -> 0
    case Node(_, rest) -> 1 + depth(rest)
  }
}

func sum(t: in Tree[Int]): Int {
  match t {
    case Leaf -> 0
    case Node(v, rest) -> v + sum(rest)
  }
}

func main(): Unit {
  println(orZero(half(10)))
  println(orZero(half(7)))
  println(orZero(quarter(12)))
  println(orZero(quarter(6)))
  match name(3) {
    case Some(s) -> println(s)
    case None -> println("none")
  }
  match name(0) {
    case Some(s) -> println(s)
    case None -> println("none")
  }
  println(describe(addParsed("one", "two")))
  println(describe(addParsed("one", "x")))
  println(describe(addParsed("y", "two")))
  match unit(true) {
    case Ok(_) -> println("unit ok")
    case Err(e) -> println(e)
  }
  match unit(false) {
    case Ok(_) -> println("unit ok")
    case Err(e) -> println(e)
  }
  val t = Node(value = 4, rest = Node(value = 5, rest = Leaf))
  println(depth(t))
  println(sum(t))
}
