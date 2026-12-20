//! records.l - records lowered from TIR on dotnet (docs/70 phase 4c, D961): construction, field reads, nested records
//! and `.copy`; `msil-via-tir-e2e.sh` runs it both ways.
package RecordsViaTirMsil

record Point {
  x: Int
  y: Int
}

record Named {
  name: String
  at: Point
  scale: Double = 1.0
}

func origin(): Point {
  Point(x = 0, y = 0)
}

func shift(p: in Point, dx: in Int): Point {
  Point(x = p.x + dx, y = p.y)
}

func norm1(p: in Point): Int {
  if p.x < 0 {
    0 - p.x + p.y
  } else {
    p.x + p.y
  }
}

func label(n: in Named): String {
  n.name + "@" + "x"
}

func moved(n: in Named): Named {
  n.copy(at = shift(n.at, 5), scale = 2.5)
}

func renamed(n: in Named, to: in String): Named {
  n.copy(name = to)
}

func main(): Unit {
  val p = Point(x = 3, y = 4)
  println(norm1(p))
  println(norm1(shift(p, -10)))
  println(origin().x)
  val n = Named(name = "pt", at = p)
  println(label(n))
  val m = moved(n)
  println(m.at.x)
  println(m.at.y)
  println(m.scale.toInt())
  println(n.at.x)
  println(renamed(m, "other").name)
  println(renamed(m, "other").at.x)
}
