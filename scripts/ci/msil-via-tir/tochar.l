//! tochar.l - the checked narrowing `.toChar()` on `Int`, `Long`, `Double`, `Float` and `Byte`, and `String.codeUnitAt`, lowered from TIR on dotnet (docs/70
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

func fromFloat(f: in Float): Char {
  f.toChar()
}

func code(s: in String, i: in Int): Int {
  s.codeUnitAt(i)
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
  println(fromFloat(69.5f32))
  println(code("a\u{00E9}", 1))
  println(fromInt(55296))
  0
}
