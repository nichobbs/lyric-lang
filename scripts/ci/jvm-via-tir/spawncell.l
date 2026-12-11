//! spawncell.l - a `var` declared in a `spawn` operand and written by a closure inside it, lowered from TIR on the JVM (docs/70 phase 4b
//! part 18, D1339): the operand is its own body, so its by-reference locals get cells as a lambda's do.
package Fixtures.SpawnCellViaTir

import Std.Core
import Std.Console as Console

func viaSpawn(): Int {
  scope {
    val t = spawn if true { var x = 0; val inner = { -> x = x + 4 }; inner(); inner(); val r: Int = x; r } else { 0 }
    val v: Int = await t
    return v
  }
}

func main(): Unit {
  Console.println("spawned=" + toString(viaSpawn()))
}
