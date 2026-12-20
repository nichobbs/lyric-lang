package ArrayZerosViaTir

import Std.Core
import Std.Console as Console

enum Mode {
  case Idle
  case Busy
}

record Cell {
  mode: Mode
  n: Int
}

ref record Bucket {
  var hits: array[2, Int]
}

func main(): Int {
  var modes: array[2, Mode]
  var cells: array[2, Cell]
  var buckets: array[3, Bucket]
  buckets[1].hits[0] = 5
  Console.println(toString(modes[1] == Idle))
  Console.println(toString(cells[1].mode == Idle))
  Console.println(toString(cells[0].n))
  Console.println(toString(buckets[1].hits[0]))
  Console.println(toString(buckets[2].hits[0]))
  0
}
