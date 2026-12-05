//! stringindex.l - `s[i]` on a `String` lowered from TIR on dotnet (docs/70 phase 4c, D1138): `String.get_Chars` with the AST
//! lowering's guard against a surrogate half, and the panic of an index out of range; `msil-via-tir-e2e.sh` runs it both ways
//! and compares the panic.
package StringIndexViaTirMsil

import Std.Core

func at(s: in String, i: in Int): Char {
  s[i]
}

func main(): Unit {
  println(at("hey", 1))
  println(at("hey", 2))
  println(at("hey", 5))
}
