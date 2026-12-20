//! generic_unsigned.l - generic functions called at `UInt` and `ULong` past the sign bit (docs/70 phase 4c part 19, D1311): the
//! comparison and the division in the generic body are unsigned in the instance (the AST path re-checked each such specialisation, M0007; the
//! typed IR's instance carries the unsigned operations).  `msil-via-tir-e2e.sh` runs it both ways and requires the same output.
package GenericUnsignedViaTirMsil

func bigger[T](a: in T, b: in T): Bool where T: Compare {
  a > b
}

func quotient[T](a: in T, b: in T): T where T: Div {
  a / b
}

func main(): Int {
  val big: ULong = 18446744073709551615u64
  val small: ULong = 1u64
  println(bigger(big, small))
  println(quotient(big, 2u64))
  val ub: UInt = 4294967295u32
  println(bigger(ub, 1u32))
  println(quotient(ub, 2u32))
  0
}
