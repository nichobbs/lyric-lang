//! tochar.l - the checked narrowing `.toChar()` on `Int`, `Long`, `Double` and `Byte` lowered from TIR on dotnet (docs/70
//! phase 4c part 10): a valid BMP scalar converts; a value past U+FFFF, a negative one and a surrogate throw
//! `OverflowException`, as the AST lowering's guard does.  `msil-via-tir-e2e.sh` runs it both ways; the last call faults.
package ToCharViaTirMsil

func fromInt(n: in Int): Char {
  n.toChar()
}

func fromLong(n: in Long): Char {
  n.toChar()
}

func fromDouble(d: in Double): Char {
  d.toChar()
}

func fromByte(b: in Byte): Char {
  b.toChar()
}

func main(): Int {
  println(fromInt(65))
  println(fromLong(66i64))
  println(fromDouble(67.9))
  println(fromByte(68.toByte()))
  println(fromInt(55295).toInt())
  println(fromInt(55296))
  0
}
