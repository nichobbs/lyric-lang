//! fields.l - assignment to the `var` fields of a record and `String.length` lowered from TIR on dotnet (docs/70 phase
//! 4c, D969); `msil-via-tir-e2e.sh` runs it both ways.
package FieldsViaTirMsil

ref record Acc {
  var total: Int
  var label: String
  var scale: Double
}

func bump(a: in Acc, n: in Int): Unit {
  a.total = a.total + n
  a.total += 1
  a.label += "!"
  a.scale *= 2.0
}

func reset(a: in Acc): Unit {
  a.total = 0
  a.label = ""
}

func width(a: in Acc): Int {
  a.label.length + toString(a.total).length
}

func main(): Unit {
  val a = Acc(total = 10, label = "ab", scale = 1.5)
  bump(a, 4)
  bump(a, 5)
  println(a.total)
  println(a.label)
  println(a.scale)
  println(width(a))
  reset(a)
  println(a.total)
  println(width(a))
}
