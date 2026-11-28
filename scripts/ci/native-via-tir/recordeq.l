//! recordeq.l - `==` and `!=` written at a type parameter and bound to a record (docs/70 phase 3c,
//! D888): the monomorphiser calls the record's structural `__eq`, so a heap record compares field by
//! field (strings by content, a nested record, a derived `Equals`), while a record with `var` fields
//! keeps identity.  `native-via-tir-e2e.sh` runs it both ways and then under AddressSanitizer.
package RecordEqViaTir

import Std.Core
import Std.Console as Console

record Person {
  name: String
  age: Int
}

record Team {
  lead: Person
  label: String
}

ref record Cell {
  var n: Int
}

func same[T](a: in T, b: in T): Bool {
  a == b
}

func differ[T](a: in T, b: in T): Bool {
  a != b
}

func main(): Unit {
  println(toString(same(Person(name = "ann", age = 3), Person(name = "ann", age = 3))))
  println(toString(same(Person(name = "ann", age = 3), Person(name = "bob", age = 3))))
  println(toString(differ(Person(name = "ann", age = 3), Person(name = "ann", age = 4))))
  println(toString(same(Team(lead = Person(name = "a", age = 1), label = "x"), Team(lead = Person(name = "a", age = 1), label = "x"))))
  println(toString(same(Team(lead = Person(name = "a", age = 1), label = "x"), Team(lead = Person(name = "a", age = 2), label = "x"))))
  val c = Cell(n = 1)
  println(toString(same(c, Cell(n = 1))))
  println(toString(same(c, c)))
  println(toString(same(7, 7)))
}
