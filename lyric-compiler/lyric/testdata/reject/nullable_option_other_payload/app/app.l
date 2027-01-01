package App

import Std.Core

// A `String?` is read as an `Option[String]` (D1711), never as another payload's.
func length(name: in String?): Option[Int] {
  name
}

func main(): Int {
  0
}
