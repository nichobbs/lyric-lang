//! ifacedefault.l - the default methods of an interface, lowered from TIR on MSIL (docs/70 phase 4c, D1419, D1473): a default is an instance
//! method of the CLR interface whose body calls the interface's other members through the receiver. An impl that omits it inherits it, one that
//! provides its own overrides it, and a generic interface's default is a generic CLR interface method.
package IfaceDefaultViaTir

import Std.Core
import Std.Collections
import Std.Console as Console

pub interface Shape {
  func area(): Int
  func name(): String
  func describe(): String {
    name() + ":" + toString(area())
  }
  func scaled(by: in Int): Int
    requires: by > 0
  {
    area() * by
  }
}

record Square {
  side: Int
}

record Rect {
  w: Int
  h: Int
}

impl Shape for Square {
  func area(): Int {
    self.side * self.side
  }
  func name(): String {
    "sq"
  }
}

impl Shape for Rect {
  func area(): Int {
    self.w * self.h
  }
  func name(): String {
    "rect"
  }
  func describe(): String {
    "custom " + name()
  }
}

pub interface Source[T] {
  func next(): T
  func twice(): List[T] {
    val xs: List[T] = newList()
    xs.add(next())
    xs.add(next())
    xs
  }
}

ref record Counter {
  var n: Int
}

impl Source[Int] for Counter {
  func next(): Int {
    self.n = self.n + 1
    self.n
  }
}

func show(s: in Shape): String {
  s.describe() + "/" + toString(s.scaled(3))
}

func main(): Unit {
  Console.println(show(Square(side = 4)))
  Console.println(show(Rect(w = 2, h = 5)))
  val sq = Square(side = 2)
  Console.println(sq.describe())
  val c = Counter(n = 0)
  val src: Source[Int] = c
  val xs = src.twice()
  Console.println(toString(xs[0]) + "," + toString(xs[1]))
}
