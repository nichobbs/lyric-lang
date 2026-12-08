package SliceOfSlices

import Std.Collections

protected type Gate {
  func open(): Int {
    7
  }
}

record Marker {
}

func total(xs: in slice[slice[Int]]): Int {
  var n = 0
  for s in xs {
    n = n + s.length
  }
  n
}

func firstOf(xs: in slice[slice[String]]): String {
  xs[1][0]
}

func totalOfRecords(xs: in slice[slice[Marker]]): Int {
  var n = 0
  for s in xs {
    n = n + s.length
  }
  n
}

func main(): Int {
  val a: slice[Int] = [1, 2, 3]
  val b: slice[Int] = [4, 5]
  val rows: slice[slice[Int]] = [a, b]
  println(toString(total(rows)))
  println(toString(rows[1][1]))
  val names: slice[slice[String]] = [["x"], ["y", "z"]]
  println(firstOf(names))
  val g = Gate()
  println(toString(g.open()))
  val m = Marker()
  println(toString(rows.length))
  val ms: slice[Marker] = [m, m]
  val groups: slice[slice[Marker]] = [ms, ms, ms]
  println(toString(totalOfRecords(groups)))
  println(toString(groups[2].length))
  0
}
