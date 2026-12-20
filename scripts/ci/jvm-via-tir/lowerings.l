//! lowerings.l - a spawn that captures an array (the task gets a copy), a `Unit` in a collection (a `null`, D271) and a method returning
//! `Self`, lowered from TIR on the JVM (docs/70 phase 4b, D1129).
package Fixtures.LoweringsViaTir

import Std.Core
import Std.Console as Console
import Std.Collections

interface Shape {
  func grow(self: in Self): Self
  func area(self: in Self): Int
}

record Sq {
  side: Int
}

impl Shape for Sq {
  func grow(self: in Sq): Sq {
    Sq(side = self.side + 1)
  }
  func area(self: in Sq): Int {
    self.side * self.side
  }
}

func arrTotal(a: in array[3, Int]): Int {
  a[0] + a[1] + a[2]
}

func spawnArr(): Int {
  val a: array[3, Int] = [1, 2, 3]
  var r = 0
  scope {
    val t = spawn arrTotal(a)
    r = await t
  }
  r
}

func spawnCopy(): Int {
  var a: array[3, Int] = [1, 2, 3]
  var r = 0
  scope {
    val t = spawn arrTotal(a)
    a[0] = 100
    r = await t
  }
  r
}

func units(): Int {
  val xs: List[Unit] = newList()
  xs.add(())
  xs.add(())
  val first = xs[0]
  xs.count
}

func selfRet(): Int {
  val s = Sq(side = 2)
  s.grow().area()
}

func main(): Int {
  Console.println(toString(spawnArr()))
  Console.println(toString(spawnCopy()))
  Console.println(toString(units()))
  Console.println(toString(selfRet()))
  0
}
