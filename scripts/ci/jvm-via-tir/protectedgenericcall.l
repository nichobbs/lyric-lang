//! protectedgenericcall.l - the members of a generic protected type, lowered from TIR on the JVM (docs/70 phase 4b part 21, D1397): an entry
//! and a function call a generic function at the type's own parameter `T`, a nested generic call is specialised at `T`, and an entry calls a
//! sibling entry by its bare name under the reentrant instance lock.  The members are `synchronized`, as the AST lowering made them (#7363).
package ProtectedGenericCallViaTir

import Std.Core
import Std.Collections
import Std.Console as Console

func ident[A](x: in A): A = x

func pair[A](x: in A): List[A] {
  val l: List[A] = newList()
  l.add(ident(x))
  l.add(x)
  l
}

protected type Cell[T] {
  var value: T
  var writes: Int

  entry set(v: in T): Unit {
    value = ident(v)
    writes = writes + 1
  }

  entry reset(v: in T): Unit {
    set(v)
    writes = writes + 1
  }

  func get(): T {
    ident(value)
  }

  func both(): List[T] {
    pair(value)
  }

  func count(): Int {
    writes
  }
}

func main(): Unit {
  val c: Cell[Int] = Cell(value = 1, writes = 0)
  c.set(5)
  Console.println(toString(c.get()))
  Console.println(toString(c.both().count))
  c.reset(9)
  Console.println(toString(c.get()))
  Console.println(toString(c.count()))
  val s: Cell[String] = Cell(value = "a", writes = 0)
  s.set("b")
  Console.println(s.get())
}
