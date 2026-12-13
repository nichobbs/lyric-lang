//! unitinstance.l - an instance of a generic function at `T = Unit`, lowered from TIR on the JVM (docs/70 phase 4b part 21, D1397): the
//! instance's `Unit` parameter is an `Object` holding `null` in its descriptor (D271), and so is the callee the call of it names, with no AST
//! copy `idg__Unit` to supply the signature.
package UnitInstanceViaTir

import Std.Core
import Std.Console as Console

func idg[T](x: in T): T = x

func firstOf[T](a: in T, b: in T): T = a

func wrap[T](x: in T): Option[T] = Some(value = x)

func main(): Unit {
  idg(())
  firstOf((), ())
  val w = wrap(())
  match w {
    case Some(_) -> Console.println("some")
    case None -> Console.println("none")
  }
  Console.println(toString(idg(3)))
}
