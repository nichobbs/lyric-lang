//! recordeqgeneric.l - `==` and `!=` written at a type parameter and bound to a record (docs/70 phase 3c,
//! D888): the monomorphiser calls the record's structural `__lyric_eq_R`, so a heap record compares field by
//! field (strings by content, a nested record, instances of a generic record whose arguments compare plainly).  Identity of a record with `var` fields is covered by
//! `tir_mono_self_test.l`: native lowers no `==` on a reference yet.  `native-via-tir-e2e.sh` runs it both ways and then under AddressSanitizer.
package RecordEqGenericViaTir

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

record Box[T] {
  value: T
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
  println(toString(same(7, 7)))
  println(toString(same(Box(value = 1), Box(value = 1))))
  println(toString(same(Box(value = 1), Box(value = 2))))
  println(toString(same(Box(value = "a"), Box(value = "a"))))
  println(toString(differ(Box(value = Person(name = "a", age = 1)), Box(value = Person(name = "a", age = 2)))))
}
