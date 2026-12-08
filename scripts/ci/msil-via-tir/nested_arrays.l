package NestedArrays

record Cell {
  n: Int
  flag: Bool
}

record Grid {
  var rows: array[2, array[3, Int]]
  name: String
}

func gridOf(): array[2, array[3, Int]] {
  var g: array[2, array[3, Int]]
  g[1][2] = 5
  g
}

func total(g: in array[2, array[3, Int]]): Int {
  var t = 0
  for row in g {
    for x in row {
      t = t + x
    }
  }
  t
}

func main(): Int {
  val a = gridOf()
  var b = a
  b[0][1] = 9
  println(toString(a[0][1]) + " " + toString(b[0][1]))
  println(toString(total(a)) + " " + toString(total(b)))
  val g = Grid(name = "g")
  g.rows[1][0] = 4
  val h = g.copy(name = "h")
  g.rows[1][0] = 8
  println(toString(h.rows[1][0]) + " " + toString(g.rows[1][0]))
  var cells: array[2, Cell]
  println(toString(cells[1].n) + " " + toString(cells[0].flag))
  val s = a.toSlice()
  println(toString(s.length))
  0
}
