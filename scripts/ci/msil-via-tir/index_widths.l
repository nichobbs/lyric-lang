//! index_widths.l - an `inout` argument that is an element of an `array[N, T]` indexed by a `Long`, a `Byte` module value and `Int.toInt`
//! lower from the typed IR (docs/70 phase 4c part 22, #10047).
package IndexWidthsViaTirMsil

val tag: Byte = 7

func bump(x: inout Int): Unit {
  x = x + 1
}

func main(): Int {
  var a: array[3, Int] = [1, 2, 3]
  val i: Long = 2
  bump(a[i])
  val n: Int = 40
  println(a[2])
  println(tag.toInt())
  println(n.toInt() + 2)
  0
}
