//! unitgeneric.l - generics instantiated at `Unit`, a `Unit` field and a function value over `Unit`, lowered from TIR on dotnet (docs/70 phase 4c part 26, D1450):
//! a `Unit` parameter of an instance is the `object` slot holding `null`, a `Unit` field read leaves nothing, a function value takes and returns `Unit` as an erased
//! `Action<object>`, and a closure keeps no field for a captured `Unit` local.  `msil-via-tir-e2e.sh` runs it both ways.
package UnitGenericViaTir

import Std.Core
import Std.Console as Console

record Wrap[T] {
  value: T
}

func idg[T](t: in T): T = t

func wrap[T](t: in T): Wrap[T] = Wrap(value = t)

func read[T](w: in Wrap[T]): T = w.value

func note(label: in String): Unit {
  Console.println(label)
}

func applyTo(f: in (Unit) -> Unit, u: in Unit): Unit {
  f(u)
}

func takes(u: in Unit): Int = 5

func capture(u: in Unit): () -> Int {
  { -> takes(u) }
}

func main(): Unit {
  val u = idg(())
  val w = wrap(u)
  val r = read(w)
  Console.println(toString(r))
  Console.println(toString(idg(note("effect"))))
  applyTo({ x: Unit -> Console.println("applied") }, ())
  Console.println(toString(capture(())()))
}
