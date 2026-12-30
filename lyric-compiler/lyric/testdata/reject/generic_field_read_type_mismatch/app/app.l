package App

import Std.Core
import Std.Collections

record Box[T] {
  value: Option[T]
}

// A field read at the enclosing generic's own parameter keeps its type (D492, #9172): `v` is a `T`, not an `Int`.
func put[T](xs: List[Int], b: in Box[T]): Unit {
  match b.value {
    case Some(v) -> xs.add(v)
    case None -> ()
  }
}

func main(): Int {
  0
}
