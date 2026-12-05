//! hostfields.l - reads of static host fields and constants lowered from TIR on dotnet (docs/70 phase 4c, docs/66, D1140): a literal
//! constant (`Int32.MaxValue`, `Math.PI`), a static field (`String.Empty`) and a static property, each resolved by the code the AST
//! lowering's `Alias.Member` read uses.
package HostFieldsViaTirMsil

import Std.Core
import Std.Console as Console

extern type Math = "System.Math"

extern type Int32 = "System.Int32"

extern type Int64 = "System.Int64"

extern type Text = "System.String"

func biggest(): Int {
  Int32.MaxValue
}

func smallest(): Long {
  Int64.MinValue
}

func area(r: in Double): Double {
  Math.PI * r * r
}

func blank(): String {
  Text.Empty
}

func headroom(n: in Int): Int {
  Int32.MaxValue - n
}

func main(): Int {
  Console.println(toString(biggest()))
  Console.println(toString(smallest()))
  Console.println(toString(area(2.0) > 12.5))
  Console.println("[" + blank() + "]")
  Console.println(toString(headroom(7)))
  return 0
}
