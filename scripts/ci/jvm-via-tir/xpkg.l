//! xpkg.l - the unions of another package (`Option` and `Result` of `Std.Core`) built and matched from TIR on the JVM
//! (docs/70 phase 4b, D936), with the symbols and layouts of the dependency read through the DefPath interner and the
//! code generator's registry.  `jvm-via-tir-e2e.sh` runs it both ways.
package XpkgViaTirJvm

import Std.Core
import Std.Console as Console

func firstOrNone(n: in Int): Option[Int] {
  if n > 0 {
    Some(value = n)
  } else {
    None
  }
}

func orZero(o: in Option[Int]): Int {
  match o {
    case Some(v) -> v
    case None -> 0
  }
}

func parse(n: in Int): Result[Int, String] {
  if n >= 0 {
    Ok(value = n)
  } else {
    Err(error = "neg")
  }
}

func show(r: in Result[Int, String]): String {
  match r {
    case Ok(v) -> "ok " + v.toString()
    case Err(e) -> "err " + e
  }
}

func nameOrDefault(o: in Option[String], d: in String): String {
  match o {
    case Some(s) -> s
    case None -> d
  }
}

func main(): Unit {
  Console.println(orZero(firstOrNone(5)).toString())
  Console.println(orZero(firstOrNone(-1)).toString())
  Console.println(show(parse(3)))
  Console.println(show(parse(-3)))
  Console.println(nameOrDefault(Some(value = "ann"), "nobody"))
  Console.println(nameOrDefault(None, "nobody"))
}
