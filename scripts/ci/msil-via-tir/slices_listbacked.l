//! slices_listbacked.l - `slice[T]` of records and unions (and `List[T].toArray()` of records) lowered from TIR on dotnet (docs/70 phase 4c, D1133): the AST lowering's `List<object>` behind a `T[]`-typed signature, so a slice built by one lowering is read by the other: a literal, `length`, an index read, a field read of an element, `for`, a parameter, a record field, and a slice returned across a function boundary.
package SlicesListBackedViaTirMsil

import Std.Core
import Std.Collections
import Std.Console as Console

record Point {
  x: Int
  y: Int
}

union Shape {
  case Circle(r: Int)
  case Square(side: Int)
}

record Cloud {
  points: slice[Point]
}

func sumX(ps: in slice[Point]): Int {
  var total = 0
  for p in ps {
    total = total + p.x
  }
  total
}

func countOf(ps: in slice[Point]): Int {
  ps.length
}

func firstY(ps: in slice[Point]): Int {
  ps[0].y
}

func makePoints(): slice[Point] {
  [Point(x = 1, y = 10), Point(x = 2, y = 20), Point(x = 3, y = 30)]
}

func area(s: in Shape): Int {
  match s {
    case Circle(r) -> r * 3
    case Square(side) -> side * side
  }
}

func totalArea(shapes: in slice[Shape]): Int {
  var total = 0
  for s in shapes {
    total = total + area(s)
  }
  total
}

func shapesDemo(): Int {
  val shapes: slice[Shape] = [Circle(r = 2), Square(side = 4), Circle(r = 1)]
  totalArea(shapes) * 100 + shapes.length
}

func cloudSum(c: in Cloud): Int {
  sumX(c.points) + c.points[2].y
}

func pointsDemo(): Int {
  val ps = makePoints()
  sumX(ps) * 1000 + countOf(ps) * 100 + firstY(ps)
}

func fromList(): Int {
  val l: List[Point] = newList()
  l.add(Point(x = 4, y = 40))
  l.add(Point(x = 5, y = 50))
  val ps = l.toArray()
  sumX(ps) * 10 + ps.length
}

func main(): Int {
  Console.println(toString(pointsDemo()))
  Console.println(toString(shapesDemo()))
  Console.println(toString(cloudSum(Cloud(points = makePoints()))))
  Console.println(toString(fromList()))
  return 0
}
